import Foundation
import StarCoreC
import StarCppBridge
import logging

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Gates large operations to prevent over-committing RAM.
///
/// Tracks `reservedBytes` (the sum of estimates for all in-flight ops) and refuses to
/// start a new op when `reservedBytes + needed > effectiveBudget()`.
///
/// There are two budgets, and the difference between them matters:
///
///   - `budget` is structural — `physicalMemory * budgetFraction`, where `physicalMemory`
///     is `MachineMemory.budgetBytes`. It answers "could this
///     machine ever do this", and is used for sizing advice and for the impossible-request
///     test in `reserve(bytes:)`.
///   - `effectiveBudget()` is the admission limit — what star may hold *right now*, given
///     what the rest of the machine is holding.
///
/// It used to gate on the structural figure alone, and that is a claim about the machine
/// dressed up as a claim about the moment. On a 128GB machine at 0.85 it says star may
/// reserve 111GB, whether star is the only thing running or is sharing the machine with a
/// 42MP Lightroom export. A 32.7MP sequence took it at its word — 14 concurrent keypoint
/// ops, 110GB reserved, 85GB actually resident — and the machine ran out of RAM and took
/// the user's window session down with it. Nothing in the accounting could have noticed,
/// because star's own footprint never came near the 111GB it was measured against.
///
/// Waiters are patient by design. A request that cannot ever fit (bigger than the
/// structural budget) is admitted immediately with an error, so every waiter that stays
/// queued is one that *can* eventually be satisfied. Beyond that, a waiter is only
/// forced over budget as a deadlock escape hatch: at most one outstanding at a time,
/// spaced by `forcedAdmissionInterval`, and never while the OS reports critical pressure.
/// That matters because waiters tend to enqueue together — they become ready at the same
/// barrier — so their deadlines also expire together, and "admit everything past its
/// deadline" would admit everything at once, which is precisely the overload the monitor
/// exists to prevent. See `drainReadyWaiters()` for what happened when the "at most one
/// outstanding" half of that was documented but not implemented.
///
/// The reality brake has one exception of its own. When it is holding work only because
/// star's own footprint is over budget, nothing is in flight that could bring it down, so
/// waiting is pointless: the next reservation goes ahead one at a time, rather than one per
/// `forcedAdmissionInterval`, for as long as the rest of the machine has room — see
/// `admitsDespiteRealityHold`.
///
/// API:
///   - `reserve(bytes:)` — call before starting heavy work; suspends until
///     the accounting budget allows it.
///   - `release(bytes:)` — call when the op finishes.
///   - `waitForMemory(needed:)` / `memoryFreed()` — no-ops retained for
///     call-site compatibility.
public actor MemoryMonitor {

    // MARK: - Singleton

    public static let shared = MemoryMonitor()

    /// `physicalMemory` is a parameter so tests can ask about a machine they are not
    /// running on; nothing in the pipeline passes it.
    public init(physicalMemory: UInt64 = MachineMemory.budgetBytes) {
        self.physicalMemory = physicalMemory
        self.systemFloorBytes = MemoryMonitor.defaultSystemFloorBytes(physicalMemory: physicalMemory)
        self.realizationSampleFloor = physicalMemory / 32
    }

    // MARK: - Configuration

    /// Fraction of physical memory star is allowed to reserve (0.1–0.95).
    /// Default 0.85 = 85%.
    private var budgetFraction: Double = 0.85

    /// How long a waiter waits before the monitor considers forcing it through.
    private var maxWaitTime: TimeInterval = 60.0

    /// Minimum gap between forced over-budget admissions.
    ///
    /// Forcing exists only so a stuck queue cannot deadlock; it is not a throughput
    /// valve. Admitting every timed-out waiter in one pass turns a congested queue
    /// into a stampede — and because waiters generally enqueue together (they all
    /// become ready at the same barrier) their deadlines all expire together, so
    /// "release everything past its deadline" means releasing *everything*.
    ///
    /// One at a time, spaced by roughly the duration of a heavy op, keeps the
    /// overshoot to a single operation. If ops are actually completing, reservations
    /// are released and the normal fits-in-budget path admits waiters long before
    /// this matters.
    private var forcedAdmissionInterval: TimeInterval = 60.0

    /// When the last over-budget waiter was forced through, if any.
    private var lastForcedAdmission: Date?

    /// When `drainReadyWaiters()` last reported that it was declining to force anything.
    /// Purely for rate-limiting that log line — see its use.
    private var lastWithholdLog: Date?

    // MARK: - Ground truth

    /// Where the monitor reads actual memory state from. Injectable so tests can drive
    /// the brake below without allocating gigabytes.
    public struct RealityProbe: Sendable {
        public var processFootprint: @Sendable () -> UInt64
        public var systemAvailable: @Sendable () -> UInt64

        public init(processFootprint: @escaping @Sendable () -> UInt64,
                    systemAvailable: @escaping @Sendable () -> UInt64) {
            self.processFootprint = processFootprint
            self.systemAvailable = systemAvailable
        }

        public static let live = RealityProbe(
          processFootprint: { star_process_footprint() },
          systemAvailable: { star_available_system_memory() }
        )
    }

    private var reality: RealityProbe = .live

    /// What star leaves to the rest of the machine: the OS, the window server, and
    /// whatever else the user is running. New admissions are refused once the system has
    /// less than this left, and `effectiveBudget()` subtracts it from what star may grow
    /// into. Below it the OS starts compressing and swapping, and that is the failure mode
    /// being avoided — an op that "fits the ledger" is no help if the machine is thrashing.
    ///
    /// Proportional, not the flat 2GB it used to be. 2GB is a reasonable share of a 16GB
    /// laptop and an absurd one on a 128GB workstation, where 2GB is 1.5% and someone is
    /// very likely running something else — which is precisely the case that killed a run:
    /// star at 85GB alongside a Lightroom export, on a machine whose floor it could not
    /// reach because 2GB free means the machine has been thrashing for a long time already.
    ///
    /// `physical / 16` is 6.25%: 8GB at 128GB, 12GB at 192GB, and clamped up to 2GB at or
    /// below 32GB so small machines keep the old behaviour.
    ///
    /// `STAR_SYSTEM_FLOOR_MB` overrides it, for CI: a 7GB hosted macOS VM can start with under
    /// 2GB free, below the default floor, so nothing is ever admitted and a run stalls.
    private var systemFloorBytes: UInt64

    private static func defaultSystemFloorBytes(physicalMemory: UInt64) -> UInt64 {
        if let text = ProcessInfo.processInfo.environment["STAR_SYSTEM_FLOOR_MB"],
           let megabytes = UInt64(text), megabytes < UInt64.max / (1024 * 1024) {
            return megabytes * 1024 * 1024
        }
        return max(2 * 1024 * 1024 * 1024, physicalMemory / 16)
    }

    /// How loudly the OS is complaining about memory.
    ///
    /// A level rather than a Bool because Darwin's two non-normal levels mean very
    /// different things.  `warn` is the system asking every application to give memory
    /// back, which a machine working through a large sequence reaches routinely and comes
    /// out of on its own; `critical` is the last notice before jetsam starts killing
    /// processes.  Collapsing the two into one flag is what put a modal "the system may
    /// stop star" alert in front of a run that then finished normally.
    enum PressureLevel: String, Sendable {
        case normal
        case warning
        case critical
    }

    /// Set by the OS memory-pressure sources.  Stays `.normal` where there are no such
    /// sources to set it — see `startPressureMonitoringIfNeeded`.
    private var pressureLevel: PressureLevel = .normal

    /// Whether the admission brake holds.  Both non-normal levels hold it: declining to
    /// start new heavy work while the system is asking for memory back costs some
    /// throughput and undoes itself, which is exactly what interrupting the user does not.
    private var underMemoryPressure: Bool { pressureLevel != .normal }
    #if canImport(Darwin)
    private var pressureSources: [DispatchSourceMemoryPressure] = []
    #endif

    /// Count of admissions the reality brake has held back, for `stats()`.
    private var realityHolds: Int = 0

    /// Count of reservations admitted one at a time past the brake, because nothing was in
    /// flight to wait for — see `admitsDespiteRealityHold`.
    private var serialAdmissions: Int = 0

    /// When `noteSerialAdmission` last logged, so a run working through a long stretch one op
    /// at a time says so once a minute rather than once per op.
    private var lastSerialAdmissionLog: Date?

    // MARK: - Realization

    /// How much of the ledger has actually turned into resident memory, measured.
    ///
    /// Every reservation is one op's worst-case peak, measured alone in a fresh process:
    /// a 24MP keypoint op reserves 5767MB and, on its own, really does peak there. The
    /// ledger then sums those peaks, and a sum of independent peaks is not the joint peak
    /// — concurrent ops reach theirs at different moments, and the allocator hands the
    /// same pages back and forth between them. Measured on an 18-core 128GB machine
    /// working a 6000x4000 sequence: ten keypoint ops in flight, 54.8GB on the ledger,
    /// process footprint 16GB and its peak over the whole hour 21GB. The over-prediction
    /// is not a rounding error, it is a factor of three.
    ///
    /// That matters because `effectiveBudget()` is denominated in *real* memory —
    /// footprint plus what the machine can spare — so a ledger running 3x ahead of
    /// reality saturates it at a third of the machine. The same run stalled every
    /// reservation for 20-35s and held star to 9 of the 18 keypoint ops its cores could
    /// have run, while 50GB sat available.
    ///
    /// So measure the over-prediction instead of arguing about it: `footprint /
    /// reservedBytes` is the fraction of the ledger that has actually landed. It is
    /// deliberately generous to safety in two ways — `footprint` includes everything star
    /// holds that no reservation covers (the image cache, the keypoint cache, the gui
    /// itself), and it is sticky at its peak — so both push the ratio *up*, toward less
    /// overcommit.
    ///
    /// Self-limiting on the case that actually killed a machine: that run had 111GB
    /// reserved against 85GB resident, a ratio of 0.77, which buys almost nothing. The
    /// correction is only large when the gap is large.
    private var realizedRatio: Double = 1.0

    /// Floor on `realizedRatio`, so the correction can never exceed 4x on the unrealized
    /// part of the ledger no matter what the probes say. Nothing measured has come close
    /// to needing more than 3x, and a bound means a wrong probe reading costs throughput
    /// rather than the machine.
    private let minRealizedRatio: Double = 0.25

    /// Below this the ratio is not sampled: with little on the ledger, `footprint` is
    /// mostly star's baseline — the gui, the image cache, the keypoint cache — and the
    /// ratio would be measuring that rather than op behaviour. It takes a few heavy ops in
    /// flight before the sum-of-peaks over-prediction this corrects is even present.
    ///
    /// Proportional for the same reason `systemFloorBytes` is: 4GB at 128GB is a couple of
    /// keypoint ops, and 4GB at 16GB is a quarter of the machine, which would mean the
    /// correction never engaged there at all.
    private let realizationSampleFloor: UInt64

    /// Asymmetric on purpose. A sample showing *more* of the ledger realized than we
    /// thought is taken immediately and in full — that is the machine telling us the
    /// overcommit is too generous, and there is no case for smoothing it. A sample
    /// showing less is eased in, so a momentary trough between one op's peak and the
    /// next's cannot open the gate wide.
    private let realizationDecay: Double = 0.1

    /// Fold the current footprint-to-ledger ratio into `realizedRatio`.
    ///
    /// Called wherever an admission decision is about to be made, which is also where
    /// both probes are being read anyway.
    private func observeRealization() {
        guard reservedBytes >= realizationSampleFloor else { return }
        let footprint = reality.processFootprint()
        guard footprint > 0 else { return }
        let sample = min(1.0, Double(footprint) / Double(reservedBytes))
        if sample >= realizedRatio {
            realizedRatio = sample
        } else {
            realizedRatio += (sample - realizedRatio) * realizationDecay
        }
        realizedRatio = min(1.0, max(minRealizedRatio, realizedRatio))
    }

    public func setRealityProbe(_ probe: RealityProbe) { self.reality = probe }

    public func setSystemFloor(bytes: UInt64) { self.systemFloorBytes = bytes }

    // MARK: - Derived limits

    private let physicalMemory: UInt64

    /// The structural ceiling: a fraction of the machine's RAM, and nothing else.
    ///
    /// Use this only for questions about what this machine could *ever* do — sizing
    /// advice, and the "this request can never fit" test in `reserve(bytes:)`. It is not
    /// the admission limit; `effectiveBudget()` is. Deciding admissions on this figure is
    /// what let a run reserve 111GB of a 128GB machine while Lightroom was exporting, with
    /// nothing in the accounting that could notice.
    private var budget: UInt64 {
        UInt64(Double(physicalMemory) * budgetFraction)
    }

    /// What star may hold right now: what it already holds, plus what the machine can
    /// spare above `systemFloorBytes`, never more than the structural `budget`.
    ///
    /// The static budget answers "how much of this machine is star allowed to use", which
    /// is the wrong question, because it is the same answer whether star is the only thing
    /// running or is sharing the machine with a 42MP Lightroom export. A 128GB machine at
    /// `maxMatMemoryFraction` 0.85 yields 111GB, and `Config.keypointConcurrency` will
    /// happily fill essentially all of it with keypoint ops alone — 14 x 7868MB = 110GB at
    /// 32.7MP. That was admitted, in full, on a machine that could not hold it.
    ///
    /// `footprint + available` is the right shape because it is stable as star grows: every
    /// page star faults in moves from `available` into `footprint` and the sum barely
    /// moves. It only shrinks when *something else* takes memory — which is exactly the
    /// signal the static budget was missing. So this is, in effect, "physical memory minus
    /// what everyone else is using".
    ///
    /// Anchoring on `footprint` rather than on `available` alone is what keeps it from
    /// starving the pipeline. When the machine has nothing to spare this collapses to
    /// `footprint`, meaning "keep what you have, finish what you are doing, start nothing
    /// new" — never to zero, so a run already underway is throttled rather than stopped.
    /// It also means the sticky footprint noted on `realityBlock()` is harmless here: those
    /// pages are charged to star either way, and a footprint that has not yet fallen back
    /// only makes this figure larger, not smaller.
    ///
    /// Comparing a predictive ledger against a measured footprint is deliberate, and it is
    /// worth being precise about what the comparison means. Rearranged, `reserved + needed
    /// <= footprint + spare` is `(reserved + needed - footprint) <= spare`: the part of the
    /// ledger that has *not* yet become resident must fit in the memory the machine
    /// actually has free. That is the right question, and both sides are like for like.
    ///
    /// What was wrong was assuming every unrealized byte will land. Each reservation is one
    /// op's worst-case peak measured alone, and concurrent ops do not peak together, so the
    /// unrealized term over-predicts — measured at 3x on the run that motivated this. So
    /// scale it by the measured `realizedRatio`, which is the same rearrangement with the
    /// correction applied to the term it belongs to:
    ///
    ///     (reserved + needed - footprint) * realizedRatio <= spare
    ///     reserved + needed                               <= footprint + spare / realizedRatio
    ///
    /// Note what does *not* change. `spare` itself is never inflated — it is real memory,
    /// measured, and the correction is applied to the prediction rather than to the fact.
    /// The collapse behaviour is untouched: when the machine has nothing to spare this
    /// still reduces to `footprint`, "keep what you have, start nothing new", because
    /// dividing zero by anything is still zero. And `budget` is still the ceiling, so the
    /// ledger cannot be talked past the structural limit however the ratio reads.
    ///
    /// Falls back to the static budget when either probe reads 0: that means the platform
    /// could not answer (see `memory_monitor.c`), not that the machine is empty.
    private func effectiveBudget() -> UInt64 {
        let ceiling = budget
        let footprint = reality.processFootprint()
        let available = reality.systemAvailable()
        guard footprint > 0, available > 0 else { return ceiling }
        // Early out on its own line so the sum below cannot overflow: past this point both
        // terms are under `physicalMemory`, where a real probe would keep them anyway. A
        // test is free to inject a footprint near `UInt64.max`, and wrapping it would
        // produce a tiny budget rather than the intended enormous one.
        guard footprint < ceiling else { return ceiling }
        let spare = available > systemFloorBytes ? available - systemFloorBytes : 0
        // Bounded below by `minRealizedRatio`, so this multiplies `spare` by at most 4 and
        // cannot overflow: 4 x physicalMemory is nowhere near UInt64.
        let allowance = UInt64(Double(spare) / max(realizedRatio, minRealizedRatio))
        return min(ceiling, footprint + allowance)
    }

    /// Bytes of page cache `OriginalReadAhead` may fill: half of what is free above the system
    /// floor once the reservations not yet resident have landed.  0 under memory pressure, or
    /// when a probe cannot answer.  Reserves nothing.
    func readAheadAllowance() -> UInt64 {
        guard pressureLevel == .normal else { return 0 }
        let footprint = reality.processFootprint()
        let available = reality.systemAvailable()
        guard footprint > 0, available > 0 else { return 0 }
        let spare = available > systemFloorBytes ? available - systemFloorBytes : 0
        let unrealized = reservedBytes > footprint
          ? UInt64(Double(reservedBytes - footprint) * realizedRatio) : 0
        return spare > unrealized ? (spare - unrealized) / 2 : 0
    }

    // MARK: - Waiter queue

    private struct Waiter {
        let id: Int
        let needed: UInt64
        let continuation: CheckedContinuation<Bool, Never>
        let deadline: Date
    }

    private var waiters: [Waiter] = []
    private var nextWaiterId = 0
    private var pollTask: Task<Void, Never>?
    /// Which polling task `pollTask` is, so one that is finishing cannot clear its replacement.
    private var pollGeneration = 0

    /// How long dropping the pools has to have been no help before they are kept again, so a
    /// machine hovering at the line does not empty and refill them on every drain.
    private var poolingRestoreDelay: TimeInterval = 5.0

    /// Since when dropping the pools has been no help, while they are still off.
    private var poolingClearSince: Date?

    /// Drain passes made so far.  Read by tests, to catch a polling loop that spins.
    private(set) var drainCount = 0

    // MARK: - Reservation tracking

    /// Sum of estimated bytes for all currently in-flight ops.
    private var reservedBytes: UInt64 = 0

    // MARK: - Stats

    private var totalWaits: Int = 0
    private var totalWaitTime: TimeInterval = 0

    // MARK: - Configuration

    /// `maxWaitTime`, `forcedAdmissionInterval` and `poolingRestoreDelay` are exposed mainly
    /// so tests can drive those paths without waiting; leave them nil in production.
    public func configure(budgetFraction: Double,
                          maxWaitTime: TimeInterval? = nil,
                          forcedAdmissionInterval: TimeInterval? = nil,
                          poolingRestoreDelay: TimeInterval? = nil) {
        self.budgetFraction = min(max(budgetFraction, 0.1), 0.95)
        if let maxWaitTime { self.maxWaitTime = max(0, maxWaitTime) }
        if let forcedAdmissionInterval {
            self.forcedAdmissionInterval = max(0, forcedAdmissionInterval)
        }
        if let poolingRestoreDelay { self.poolingRestoreDelay = max(0, poolingRestoreDelay) }
        // Appended a piece at a time: as one `+` chain of eight interpolations, each with its
        // own literal arithmetic, this is more than the Swift 6.4 type checker will solve in
        // time, and the build fails on it outright.
        var message = "MemoryMonitor configured: budgetFraction=\(self.budgetFraction), "
        message += "physical=\(physicalMemory / (1024*1024*1024))GB, "
        message += "budget=\(budget / (1024*1024))MB, "
        message += "admitting up to \(effectiveBudget() / (1024*1024))MB right now "
        message += "(system floor \(systemFloorBytes / (1024*1024))MB, "
        message += "\(reality.systemAvailable() / (1024*1024))MB available), "
        message += "maxWait=\(Int(self.maxWaitTime))s, "
        message += "forcedGap=\(Int(self.forcedAdmissionInterval))s"
        // "admitting right now" and "available" move with system load: key on the settings.
        let key = "\(self.budgetFraction)|\(physicalMemory)|\(budget)|\(self.maxWaitTime)|\(self.forcedAdmissionInterval)"
        if LogOnChange.configBlock.changed("MemoryMonitor", key) {
            Log.i(message)
        }
    }

    // MARK: - Public API

    /// No-op — retained for call-site compatibility.
    /// Reservation accounting in `reserve(bytes:)` already prevents over-commit.
    public func waitForMemory(needed: UInt64) async {}

    /// No-op — retained for call-site compatibility.
    /// Waiters are drained in `release(bytes:)`.
    public func memoryFreed() {}

    /// Like `reserve(bytes:)`, but throws `CancellationError` when the task is cancelled
    /// while parked.  Nothing is booked then, so do not release: with
    /// `try await reserveOrCancel(...)`, work, release, the release cannot follow a
    /// reservation that was not granted.
    public func reserveOrCancel(bytes: UInt64) async throws {
        if await reserve(bytes: bytes) == false { throw CancellationError() }
    }

    /// Reserve `bytes` of budget before starting heavy op work.
    /// Suspends until `reservedBytes + bytes <= effectiveBudget()`.
    /// Call `release(bytes:)` when the op finishes.
    /// Returns false only when the task was cancelled while parked; nothing is booked then,
    /// so the caller must not release.  Prefer `reserveOrCancel(bytes:)`.
    public func reserve(bytes: UInt64) async -> Bool {
        guard bytes > 0 else { return true }

        // A single request bigger than the whole budget can never fit, so queueing it
        // would block until the timeout no matter what else happens.  Admit it now and
        // say so — either the estimate or the budget is wrong, and that is worth
        // knowing.  This is also what makes it safe for the queue below to be patient:
        // every waiter that remains queued *can* eventually fit.
        //
        // Deliberately the structural `budget` and not `effectiveBudget()`.  This branch
        // admits IMMEDIATELY and ungated, so testing it against a figure that shrinks when
        // the machine is busy would invert the whole gate: a 7.8GB keypoint op would be
        // declared impossible and waved straight through at exactly the moment there is no
        // room for it.  The question here is only whether the request could ever fit on
        // this machine at all.
        if bytes > budget {
            reservedBytes += bytes
            postWarning(StarWarning(
              kind: .oversizedReservation,
              severity: .critical,
              message: localized("warning.oversized_reservation.message",
                                 bytes.humanReadableBytes,
                                 budget.humanReadableBytes),
              suggestion: localized("warning.oversized_reservation.suggestion")
            ))
            return true
        }

        startPressureMonitoringIfNeeded()

        // Re-measure how much of the ledger is real before deciding on it.
        observeRealization()

        // The ledger says there is room. Check reality agrees before believing it.
        let admissionBudget = effectiveBudget()
        //
        // Never ahead of anyone already queued: a request that arrives while others wait
        // joins the back of the queue, and the drain admits them in order.
        if waiters.isEmpty, reservedBytes + bytes <= admissionBudget {
            if let blocked = realityBlock() {
                if admitsDespiteRealityHold(bytes, alreadyAdmitted: reservedBytes)
                {
                    reservedBytes += bytes
                    noteSerialAdmission(bytes, heldBecause: blocked)
                    return true
                }
                realityHolds += 1
                Log.w("MemoryMonitor: ledger has room for \(bytes / (1024*1024))MB but " +
                      "\(blocked) — waiting instead of admitting")
            } else {
                reservedBytes += bytes
                Log.d("MemoryMonitor: reserved \(bytes / (1024*1024))MB — " +
                      "total=\(reservedBytes / (1024*1024))MB / \(admissionBudget / (1024*1024))MB")
                return true
            }
        }

        // Say so when it is the *machine* refusing rather than star's own accounting: this
        // request would have fitted the structural budget and was held only because
        // something else is holding the memory. Without this the user sees an unexplained
        // slowdown — the run simply gets slower, with no warning until the machine drops
        // below the floor, which it may never do. Reusing `lowSystemMemory` rather than
        // adding a kind because its two sentences already say exactly the right thing —
        // memory is tight, so this reservation waits while everything already running
        // carries on — and `StarWarnings` dedups by kind so a throttled run posts it once
        // rather than per waiter.
        //
        // The `spare` test is what keeps the sentence true. Being over `admissionBudget`
        // means only that star's *ledger* is full, and on a large machine the ledger fills
        // long before the machine does: a 128GB workstation with 50GB genuinely free posted
        // "Only 50.3GB of memory is free on this machine" once a second for minutes,
        // because the ledger's predicted peaks had saturated a budget denominated in real
        // bytes. A warning that names a figure the user can see in Activity Monitor has to
        // agree with it. So say it only when the machine really cannot fit this op right
        // now — free memory, above the floor star leaves alone, is less than the op needs.
        // Ledger-only stalls still reach the log line below, which is where a throughput
        // question gets answered anyway.
        let available = reality.systemAvailable()
        let spare = available > systemFloorBytes ? available - systemFloorBytes : 0
        if reservedBytes + bytes > admissionBudget, reservedBytes + bytes <= budget,
           available > 0, spare < bytes
        {
            postWarning(StarWarning(
              kind: .lowSystemMemory,
              severity: .warning,
              message: localized("warning.low_system_memory.message",
                                 available.humanReadableBytes),
              suggestion: localized("warning.low_system_memory.suggestion")
            ))
            logSystemMemoryBreakdownIfDue()
        }

        let startTime = Date()
        // Appended a piece at a time: as one `+` chain this is more than the Swift 6.4 type
        // checker will solve in time, and the build fails on it outright.
        var message = "MemoryMonitor: waiting to reserve \(bytes / (1024*1024))MB — "
        message += "reserved=\(reservedBytes / (1024*1024))MB, budget=\(admissionBudget / (1024*1024))MB"
        if admissionBudget < budget {
            message += " (narrowed from \(budget / (1024*1024))MB — the rest of the machine is "
            message += "holding memory star cannot have; "
            message += "\(reality.systemAvailable() / (1024*1024))MB available, "
            // The ratio is the other half of any "why is this stalling" question:
            // near 1.00 the ledger is real and the stall is the machine, well under
            // it the ledger is predicted peaks that are not landing together.
            message += "ledger realized=\(String(format: "%.2f", realizedRatio)))"
        }
        Log.i(message)

        // When memory is what this waits for, the GPU pools give theirs back.  A waiter held
        // only by the ledger leaves them alone: pooled bytes are not on the ledger.
        if droppingPoolsCanHelp(admissionBudget: admissionBudget, blocked: realityBlock()) {
            stopPooling()
        }

        let id = nextWaiterId
        nextWaiterId += 1
        let deadline = Date().addingTimeInterval(maxWaitTime)
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                waiters.append(Waiter(
                    id: id,
                    needed: bytes,
                    continuation: continuation,
                    deadline: deadline
                ))
                startPollingIfNeeded()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }

        if !granted {
            // Cancelled while parked: nothing was booked, so the ledger is untouched.
            Log.i("MemoryMonitor: reservation of \(bytes / (1024*1024))MB cancelled while waiting")
            return false
        }

        // The drain booked this grant before it resumed us (see `drainReadyWaiters`), so a
        // release or reserve that ran between the resume and this line saw it.

        let elapsed = Date().timeIntervalSince(startTime)
        totalWaits += 1
        totalWaitTime += elapsed
        Log.i("MemoryMonitor: reservation granted after \(String(format: "%.1f", elapsed))s — " +
              "reserved=\(reservedBytes / (1024*1024))MB")
        return true
    }

    /// Removes a parked waiter whose task was cancelled and resumes it as not granted.
    /// A waiter the drain already granted is no longer in the list; it keeps its grant
    /// and the caller releases it.
    private func cancelWaiter(id: Int) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
        if waiters.isEmpty {
            pollTask?.cancel()
            pollTask = nil
            restorePooling("no reservations waiting")
        }
    }

    /// Release a previously granted reservation.  Wakes any ops waiting to reserve.
    public func release(bytes: UInt64) {
        guard bytes > 0 else { return }
        reservedBytes = reservedBytes >= bytes ? reservedBytes - bytes : 0
        Log.d("MemoryMonitor: released \(bytes / (1024*1024))MB — " +
              "total=\(reservedBytes / (1024*1024))MB")
        drainReadyWaiters()
    }

    /// What the resource governor reads: the ledger against the admission budget, the
    /// number of ops parked waiting for memory, and the process's real footprint.
    public struct Snapshot: Sendable {
        public let reservedBytes: UInt64
        public let admissionBudgetBytes: UInt64
        public let waiting: Int
        public let footprintBytes: UInt64
        public let underPressure: Bool
    }

    public func snapshot() -> Snapshot {
        Snapshot(reservedBytes: reservedBytes,
                 admissionBudgetBytes: effectiveBudget(),
                 waiting: waiters.count,
                 footprintBytes: reality.processFootprint(),
                 underPressure: underMemoryPressure)
    }

    /// Returns a summary of memory monitor stats for logging.
    public func stats() -> String {
        let footprint = reality.processFootprint()
        // The gap between these two is the whole reason the reality brake exists: what
        // the ledger knows about versus what the process is actually holding.
        let unaccounted = footprint > reservedBytes ? footprint - reservedBytes : 0
        let effective = effectiveBudget()
        let mib: UInt64 = 1024 * 1024
        let avgWait = totalWaits > 0 ? String(format: "%.1f", totalWaitTime / Double(totalWaits)) : "0"
        // Both figures, because which one is binding is the question a stalled run
        // raises: a gap between them means something else on the machine is holding
        // memory star would otherwise have been allowed to use.
        let physical = effective < budget ? " (of \(budget / mib)MB physical)" : ""
        // The ledger-to-reality ratio the admission budget is being scaled by. A low
        // figure is the normal state of a healthy parallel run, not a fault: it means
        // the per-op peaks are not landing together.
        let realized = String(format: "%.2f", realizedRatio)
        let pressure = underMemoryPressure ? ", UNDER PRESSURE (\(pressureLevel.rawValue))" : ""
        return """
            MemoryMonitor: \(totalWaits) waits, \
            avg \(avgWait)s, \
            \(waiters.count) queued, \
            reserved=\(reservedBytes / mib)MB / \(effective / mib)MB\(physical), \
            footprint=\(footprint / mib)MB \
            (unaccounted \(unaccounted / mib)MB), \
            realized=\(realized), \
            systemFree=\(reality.systemAvailable() / mib)MB, \
            floor=\(systemFloorBytes / mib)MB, \
            realityHolds=\(realityHolds)\(pressure)
            """
    }

    // MARK: - Estimation helpers

    public nonisolated static func estimatedImageBytes(
        width: Int,
        height: Int,
        componentsPerPixel: Int = 3,
        bytesPerComponent: Int = 2
    ) -> UInt64 {
        UInt64(width) * UInt64(height) * UInt64(componentsPerPixel) * UInt64(bytesPerComponent)
    }

    // MARK: - Reality brake

    /// Why a reservation is being held back by actual memory state, or nil if reality
    /// permits it.
    ///
    /// The ledger above is predictive: it knows what an op *intends* to allocate. This
    /// is the opposite — it knows what is actually resident, including everything the
    /// ledger never hears about: per-frame state retained on frames
    /// (`cachedFinalHorizonMask`, `outlierImageData`), the unbounded `KeypointCache`,
    /// any path that allocates without reserving, and allocator slack.
    ///
    /// Deliberately a brake rather than a co-equal gate. It refuses only once reality
    /// has already crossed the line, never on `footprint + needed`, because process
    /// footprint does not drop promptly when memory is freed back to the allocator —
    /// measured on this codebase, an op that allocates and frees 450MB leaves the
    /// footprint at its peak. Gating on `footprint + needed` would therefore starve
    /// admissions permanently after the first heavy frame.
    ///
    /// A held-back reservation becomes a normal waiter, so the forced-admission escape
    /// hatch still applies and the brake cannot deadlock the pipeline.  And when nothing at
    /// all is in flight the brake is not waiting for anything, so it lets work through one
    /// reservation at a time instead — see `admitsDespiteRealityHold`.
    ///
    /// `effectiveBudget()` now covers the same ground continuously rather than as a
    /// threshold, and it is the part that does the work: the two tests below are worst-case
    /// backstops that only fire once things are already bad. Neither of them fired at all
    /// during the run that motivated this. The footprint test could not — star peaked at
    /// 85.6GB against a 111.4GB budget, comfortably under, while the machine died — and the
    /// available-memory test could not either, because `star_available_system_memory()` was
    /// counting dirty anonymous pages as available. Both are fixed, and both are still the
    /// wrong shape for the job on their own, which is why the budget moved instead.
    private func realityBlock() -> String? {
        if underMemoryPressure {
            return "the OS reports \(pressureLevel.rawValue)-level memory pressure"
        }
        let footprint = reality.processFootprint()
        if footprint > 0, footprint >= budget {
            postWarning(StarWarning(
              kind: .footprintOverBudget,
              severity: .warning,
              message: localized("warning.footprint_over_budget.message",
                                 footprint.humanReadableBytes,
                                 budget.humanReadableBytes),
              suggestion: localized("warning.footprint_over_budget.suggestion")
            ))
            return "process footprint \(footprint / (1024*1024))MB is already at or past " +
                   "the \(budget / (1024*1024))MB budget — the ledger is under-counting " +
                   "by at least \(footprint > reservedBytes ? (footprint - reservedBytes) / (1024*1024) : 0)MB"
        }
        let available = reality.systemAvailable()
        if available > 0, available < systemFloorBytes {
            postWarning(StarWarning(
              kind: .lowSystemMemory,
              severity: .warning,
              message: localized("warning.low_system_memory.message", available.humanReadableBytes),
              suggestion: localized("warning.low_system_memory.suggestion")
            ))
            logSystemMemoryBreakdownIfDue()
            return "only \(available / (1024*1024))MB available system-wide, floor is " +
                   "\(systemFloorBytes / (1024*1024))MB"
        }
        return nil
    }

    /// Whether a reservation the reality brake is holding should go ahead anyway, because
    /// holding it cannot help.
    ///
    /// The brake holds new work so that work already in flight can finish and give its memory
    /// back.  With nothing in flight there is nothing to wait for: a footprint over budget is
    /// then memory star is holding outside any reservation — caches, retained per-frame state,
    /// allocator slack — and no release is coming that would shrink it.  Holding only parks
    /// the queue on the forced-admission timer instead, one op per `forcedAdmissionInterval`
    /// however quickly the ops themselves finish.  That is what a 36GB M5 Max spent twelve
    /// hours doing, 11GB free and its GPU idle, on ops that each finished in a second or two.
    ///
    /// So admit one, and only one — `alreadyAdmitted` must be zero — and the next waits for it
    /// to be released, as though the queue were one wide.  The overshoot stays a single op,
    /// which is all forcing ever allowed; the minute between ops goes.
    ///
    /// Only while the rest of the machine is fine: the OS reports no pressure, and what it has
    /// free above the floor star leaves alone covers this op outright.  When either fails,
    /// waiting *can* help — the rest of the machine may give memory back — and the
    /// forced-admission path keeps the say it always had.
    private func admitsDespiteRealityHold(_ needed: UInt64, alreadyAdmitted: UInt64) -> Bool {
        guard alreadyAdmitted == 0, pressureLevel == .normal else { return false }
        let available = reality.systemAvailable()
        guard available > systemFloorBytes else { return false }
        return available - systemFloorBytes >= needed
    }

    private func noteSerialAdmission(_ bytes: UInt64, heldBecause blocked: String) {
        serialAdmissions += 1
        let now = Date()
        guard lastSerialAdmissionLog.map({ now.timeIntervalSince($0) >= 60 }) ?? true
        else { return }
        lastSerialAdmissionLog = now
        var message = "MemoryMonitor: admitting \(bytes / (1024*1024))MB although \(blocked) — "
        message += "nothing is in flight that could free it, so waiting would only idle the "
        message += "queue.  Admitting one reservation at a time while the machine has room "
        message += "(\(serialAdmissions) so far)."
        Log.w(message)
    }

    /// Begin watching the machine, independently of whether anything has reserved yet.
    ///
    /// `reserve()` also calls this, but lazily is not soon enough: until the first
    /// reservation the process is deaf to memory pressure, and the phases before it —
    /// loading a sequence, probing a video, generating previews — are perfectly capable of
    /// filling memory.  Clients call this at startup via `Callbacks.installWarningHandler()`.
    public func startMonitoring() {
        startPressureMonitoringIfNeeded()
    }

    /// Start listening for OS memory-pressure notifications. Idempotent.
    ///
    /// Darwin only, and a no-op elsewhere: memory-pressure sources are part of Dispatch's
    /// Darwin overlay, not of swift-corelibs-libdispatch, so `DispatchSourceMemoryPressure`
    /// and `makeMemoryPressureSource` do not exist on Linux or Windows. Referring to them
    /// unconditionally is what broke the Windows build.
    ///
    /// Losing this costs the third of the reality brake's three signals. The other two —
    /// the process footprint against its reservations, and the system-available floor —
    /// are implemented for every platform in `memory_monitor.c` and still apply, so the
    /// brake degrades rather than disappearing. The level simply stays `.normal`.
    ///
    /// One source per level rather than one source reading `.data`: the event handler is
    /// a `sending` closure, and capturing the source in order to read `.data` off it
    /// would pull a non-Sendable value into that closure. Splitting by mask means each
    /// handler captures only a `PressureLevel`.
    private func startPressureMonitoringIfNeeded() {
        #if canImport(Darwin)
        guard pressureSources.isEmpty else { return }
        let states: [(DispatchSource.MemoryPressureEvent, PressureLevel)] = [
            ([.critical], .critical),
            ([.warning], .warning),
            ([.normal], .normal),
        ]
        for (mask, level) in states {
            let source = DispatchSource.makeMemoryPressureSource(
              eventMask: mask,
              queue: .global(qos: .utility)
            )
            // Capture nothing but the level — going through `shared` rather than `self`
            // keeps this closure Sendable, which `setEventHandler` requires.
            source.setEventHandler { @Sendable in
                Task { await MemoryMonitor.shared.pressureChanged(level: level) }
            }
            source.activate()
            pressureSources.append(source)
        }
        #endif
    }

    /// Internal rather than private because it is the only way in: the events themselves
    /// come from the OS, and no test can make a machine run out of memory on cue.
    func pressureChanged(level: PressureLevel) {
        guard level != pressureLevel else { return }
        let previous = pressureLevel
        pressureLevel = level

        // Detail at info, because the user-facing sentences below are posted as warnings
        // and log themselves — two lines saying the same thing is noise.
        if level != .normal {
            let reservedMB = reservedBytes / (1024*1024)
            let footprintMB = reality.processFootprint() / (1024*1024)
            Log.i("""
                  MemoryMonitor: OS memory pressure \(previous.rawValue) → \
                  \(level.rawValue) — holding new reservations \
                  (reserved \(reservedMB)MB, footprint \
                  \(footprintMB)MB)
                  """)
        }

        // The GPU pyramid builders keep textures between builds; give that memory back the
        // moment the OS asks for any.
        if level != .normal { GPUOps.trimTexturePool() }

        switch level {
        case .normal:
            Log.i("MemoryMonitor: memory pressure cleared, resuming admissions")
            drainReadyWaiters()

        case .warning:
            // Deliberately not critical.  At this level the system is asking for memory
            // back, not about to take it: a machine working through a large sequence
            // crosses into warn and back out of it on its own, and a run that gets this
            // far usually finishes.  Clients that interrupt the user for `critical` do not
            // interrupt for this, so it reaches the log, the cli's warning line, the Kotlin
            // client's banner and the run marker's breadcrumb — which is what keeps a run
            // killed after nothing worse than warn level diagnosable — without stopping
            // anybody's work.
            postWarning(StarWarning(
              kind: .memoryPressure,
              severity: .warning,
              message: localized("warning.memory_pressure_mild.message",
                                 reality.processFootprint().humanReadableBytes),
              suggestion: localized("warning.memory_pressure_mild.suggestion")
            ))

        case .critical:
            // The most important warning star can issue.  On Darwin this notification is
            // the last thing the system says before jetsam begins killing processes, and
            // the kill itself arrives as an uncatchable SIGKILL — so this is the only
            // moment at which an out-of-memory death can be announced while it is still
            // in the future.
            postWarning(StarWarning(
              kind: .memoryPressure,
              severity: .critical,
              message: localized("warning.memory_pressure.message",
                                 reality.processFootprint().humanReadableBytes),
              suggestion: localized("warning.memory_pressure.suggestion")
            ))
        }
    }

    /// Hand a warning to `StarWarnings` without making the caller async.
    ///
    /// `realityBlock()` and `drainReadyWaiters()` are synchronous and are called from the
    /// release path and the poll loop; awaiting another actor from them would put the
    /// admission gate behind the warning system, which is backwards.  `StarWarning` is
    /// `Sendable`, so handing it off costs nothing.  Dedup lives in `StarWarnings`, which
    /// matters here: `realityBlock()` is evaluated on every drain pass.
    private func postWarning(_ warning: StarWarning) {
        Task { await StarWarnings.shared.post(warning) }
    }

    /// When the breakdown below was last logged.
    private var lastBreakdownLog: Date?

    /// Log what `systemAvailable()` is made of, at most once a minute, while the gate is
    /// blocked on low system memory.  The one figure in the warning cannot say whether
    /// memory is really short or merely not counted as reclaimable (compressor, inactive
    /// pages), which is the question a long stall on a small CI runner leaves open.
    private func logSystemMemoryBreakdownIfDue() {
        let now = Date()
        if let last = lastBreakdownLog, now.timeIntervalSince(last) < 60 { return }
        var b = StarMemoryBreakdown()
        guard star_system_memory_breakdown(&b) == 0 else { return }
        lastBreakdownLog = now
        func mb(_ v: UInt64) -> String { "\(v / (1024*1024))MB" }
        Log.i("""
              MemoryMonitor: system memory low — total=\(mb(b.total)), \
              counted as available=\(mb(b.available)) \
              (free \(mb(b.free_bytes)) + purgeable \(mb(b.purgeable)) + \
              file cache \(mb(b.file_backed))); not counted: \
              inactive \(mb(b.inactive)), active \(mb(b.active)), wired \(mb(b.wired)), \
              anonymous \(mb(b.anonymous)), compressed \(mb(b.compressed)); \
              floor=\(mb(UInt64(systemFloorBytes)))
              """)
    }

    // MARK: - GPU pools

    /// Whether giving back what the GPU pools hold could get a waiter admitted.  An idle pool
    /// is footprint no reservation covers, so it matters only through the machine's side of
    /// admission: a budget narrowed below the structural one, the reality brake, or memory
    /// pressure.  A full ledger is not helped by it.
    private func droppingPoolsCanHelp(admissionBudget: UInt64, blocked: String?) -> Bool {
        admissionBudget < budget || blocked != nil || pressureLevel != .normal
    }

    /// Turns pooling off, which empties the pools at once.
    private func stopPooling() {
        poolingClearSince = nil
        let pooled = GPUOps.texturePoolStats.heldBytes
        if GPUOps.setPoolingAllowed(false) {
            Log.i("MemoryMonitor: GPU resource pools off while reservations wait for memory — " +
                  "released \(pooled / (1024*1024))MB of pooled textures")
        }
    }

    private func restorePooling(_ why: String) {
        poolingClearSince = nil
        if GPUOps.setPoolingAllowed(true) {
            Log.i("MemoryMonitor: \(why) — GPU resource pools back on")
        }
    }

    /// One drain's say over pooling while waiters remain: off as soon as it can help, on
    /// again once it has been no help for `poolingRestoreDelay`.
    private func followPooling(canHelp: Bool, now: Date) {
        if canHelp {
            stopPooling()
        } else if !GPUOps.poolingAllowed {
            let since = poolingClearSince ?? now
            poolingClearSince = since
            if now.timeIntervalSince(since) >= poolingRestoreDelay {
                restorePooling("waiting is no longer for memory the pools hold")
            }
        }
    }

    // MARK: - Internal

    private func startPollingIfNeeded() {
        guard pollTask == nil, !waiters.isEmpty else { return }
        pollGeneration += 1
        let generation = pollGeneration
        pollTask = Task { [weak self] in
            while true {
                guard let self else { break }
                let hasWaiters = await self.hasWaiters()
                guard hasWaiters else { break }
                // A cancelled task's sleep throws at once: carrying on would spin.
                do { try await Task.sleep(nanoseconds: UInt64(0.5 * 1_000_000_000)) }
                catch { return }
                await self.drainReadyWaiters()
            }
            await self?.stopPolling(generation: generation)
        }
    }

    private func hasWaiters() -> Bool { !waiters.isEmpty }

    private func stopPolling(generation: Int) {
        if generation == pollGeneration { pollTask = nil }
    }

    private func drainReadyWaiters() {
        drainCount += 1
        let now = Date()
        // Use speculative accounting so a single release() doesn't unblock all
        // waiters simultaneously — each granted waiter reduces available headroom
        // for subsequent ones in the same drain pass.
        var speculativeReserved = reservedBytes
        var released: [Waiter] = []
        var remaining: [Waiter] = []

        // A timed-out waiter may be forced over budget, but at most one per drain, no more
        // often than forcedAdmissionInterval, and only while the two conditions below
        // hold.  Waiters are appended in FIFO order, so the oldest eligible one wins and
        // nothing starves.
        //
        // Both conditions are load-bearing, and their absence is what turned a stalled
        // run into a dead machine.  Forcing was unconditional: one op per minute, forever,
        // with no ceiling.  On a 32.7MP sequence that ratcheted the ledger from 111GB to
        // 151GB — five 7.8GB admissions in five minutes — and two of the five went through
        // *after* the OS reported memory pressure, one of them after `critical`.  The
        // machine took the window server down with it.
        //
        //   - `atOrUnderBudget`: only force when the ledger is not ALREADY over the
        //     structural budget.  Since nothing but forcing can put it over, this is
        //     exactly "at most one forced admission outstanding at a time", which bounds
        //     the ledger at `budget` plus one reservation.  That is what the comment here
        //     always claimed ("keeps the overshoot to a single operation") and what the
        //     code did not do.  Deliberately the structural `budget` and not
        //     `effectiveBudget()`: when the machine is full the effective figure sits below
        //     the ledger more or less permanently, and gating the escape hatch on it would
        //     be no escape hatch at all.
        //   - not `.critical`: at this level jetsam is the next thing to happen, and the
        //     kill arrives as an uncatchable SIGKILL.  Starting more heavy work is how a
        //     run gets killed rather than merely delayed; a stall is recoverable and a
        //     SIGKILL is not.  Warn level still forces, because a long sequence crosses
        //     into warn and back out of it routinely and stalling there would be its own
        //     bug.
        //
        // The residual risk is a chain of nested reservations two deep — an op holding one
        // reservation while waiting for a second, twice over.  One level deep still
        // resolves: the single forced admission completes, releases both, and the ledger
        // falls back under budget for the next one.
        let atOrUnderBudget = reservedBytes <= budget
        var mayForce = (lastForcedAdmission.map {
            now.timeIntervalSince($0) >= forcedAdmissionInterval
        } ?? true) && atOrUnderBudget && pressureLevel != .critical

        // Evaluated once per drain, not per waiter — it reads the process footprint.
        // Note this does NOT gate the forced path below: forcing is the deadlock escape
        // hatch, and reality being unhappy is exactly when a stuck queue must still
        // eventually make progress — subject to the two limits above, which is where
        // reality now gets its say.
        let blocked = realityBlock()
        if let blocked, !waiters.isEmpty {
            Log.d("MemoryMonitor: holding \(waiters.count) waiter(s) — \(blocked)")
        }

        // Recomputed per drain rather than per waiter: it reads both probes.
        observeRealization()
        let admissionBudget = effectiveBudget()

        // Rate-limited because this is the steady state of a throttled run, and
        // `drainReadyWaiters()` runs twice a second while anyone is parked: unthrottled it
        // would be the loudest thing in the diagnostic log of exactly the run someone needs
        // to read. Once a minute is enough to show how long the stall lasted.
        if !waiters.isEmpty, !mayForce, !atOrUnderBudget || pressureLevel == .critical,
           lastWithholdLog.map({ now.timeIntervalSince($0) >= 60 }) ?? true
        {
            lastWithholdLog = now
            // Appended a piece at a time: as one `+` chain this is more than the Swift 6.4
            // type checker will solve in time, and the build fails on it outright.
            var message = "MemoryMonitor: \(waiters.count) waiter(s) held with forced admission "
            message += "withheld — "
            if atOrUnderBudget {
                message += "the OS reports critical memory pressure"
            } else {
                message += "the ledger is already \((reservedBytes - budget) / (1024*1024))MB "
                message += "over the \(budget / (1024*1024))MB budget from an earlier forced "
                message += "admission"
            }
            message += ". Waiting for in-flight work to finish rather than adding to it."
            Log.i(message)
        }

        for waiter in waiters {
            if blocked == nil, speculativeReserved + waiter.needed <= admissionBudget {
                released.append(waiter)
                speculativeReserved += waiter.needed
                continue
            }

            // Held by reality alone, with nothing in flight to wait for: the oldest waiter
            // that fits goes now rather than at the next forced admission.  At most one per
            // drain, since admitting it makes `speculativeReserved` non-zero.
            if let blocked, speculativeReserved + waiter.needed <= admissionBudget,
               admitsDespiteRealityHold(waiter.needed, alreadyAdmitted: speculativeReserved)
            {
                noteSerialAdmission(waiter.needed, heldBecause: blocked)
                released.append(waiter)
                speculativeReserved += waiter.needed
                continue
            }

            if mayForce, now >= waiter.deadline {
                // Two different reasons a waiter can be sitting here, and the ledger is
                // only one of them: since the reality brake can hold a waiter while the
                // ledger still has room, `projected` may be UNDER budget. Subtracting
                // unconditionally underflows — this trapped as soon as the brake landed.
                let projected = speculativeReserved + waiter.needed
                // Only subtracted when `projected` is over: the other branch would underflow.
                let overMB = projected > admissionBudget
                    ? (projected - admissionBudget) / (1024*1024) : 0
                let budgetMB = admissionBudget / (1024*1024)
                let projectedMB = projected / (1024*1024)
                let why = projected > admissionBudget
                    ? "this puts us \(overMB)MB over the \(budgetMB)MB budget"
                    : "the ledger has room (\(projectedMB)MB of \(budgetMB)MB) but \(blocked ?? "reality disagreed")"
                let neededMB = waiter.needed / (1024*1024)
                let waitedS = String(format: "%.0f", now.timeIntervalSince(waiter.deadline) + maxWaitTime)
                let intervalS = Int(forcedAdmissionInterval)
                Log.w("""
                      MemoryMonitor: forcing waiter \(waiter.id) \
                      (\(neededMB)MB) through — waited \
                      \(waitedS)s, \(why). Further forced admissions \
                      held for \(intervalS)s, and none at all until \
                      this one is released, so \(waiters.count - 1) \
                      other waiter(s) do not pile on.
                      """)
                released.append(waiter)
                speculativeReserved += waiter.needed
                lastForcedAdmission = now
                mayForce = false
                continue
            }

            remaining.append(waiter)
        }

        waiters = remaining
        // Book the grants now, on the actor, before any waiter runs again. Booking after the
        // resume left a window in which other reservations saw the headroom as free and the
        // ledger went over budget.
        reservedBytes = speculativeReserved
        for waiter in released { waiter.continuation.resume(returning: true) }

        if waiters.isEmpty {
            pollTask?.cancel()
            pollTask = nil
            restorePooling("no reservations waiting")
        } else {
            followPooling(canHelp: droppingPoolsCanHelp(admissionBudget: admissionBudget,
                                                        blocked: blocked),
                          now: now)
        }
    }
}
