import Foundation
import logging
import StarCppBridge

/*

This file is part of the Starry Timelapse Airplane Remover (star).

star is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

star is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with star. If not, see <https://www.gnu.org/licenses/>.

*/

/// Something star noticed about the machine that the user would want to know before it
/// becomes a crash.
///
/// The motivating case: `MemoryMonitor` already receives the OS memory-pressure
/// notification, already measures the process footprint against its budget, and already
/// knows when system-available memory is under its floor.  Before this type existed all
/// three signals terminated inside the admission gate — they throttled `reserve()` and
/// wrote a `Log.w`, and that was the end of them.  A user watching the cli saw a normal
/// progress display right up until the OS killed the process, and a user in the gui saw
/// nothing at all.
///
/// `Codable` because the last warning issued is recorded into the `RunMarker`, which is
/// what lets the *next* launch say "it ran out of memory" about a kill it could not
/// possibly have caught as it happened.
public struct StarWarning: Sendable, Codable, Equatable {

    /// What was noticed.  The kind is also the dedup key in `StarWarnings`, so add cases
    /// for genuinely distinct conditions rather than for variations of one condition's
    /// wording.
    ///
    /// `CaseIterable` so that a test can insist every kind has been classified by
    /// `describesAPassingCondition` — a `switch` is exhaustive at compile time, but the two
    /// *lists* a banner's behaviour depends on are not.
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// The OS reported memory pressure (`DispatchSource.MemoryPressureEvent`).  On
        /// Darwin this is the last warning the system gives before jetsam starts killing.
        case memoryPressure

        /// System-wide available memory has fallen below `MemoryMonitor`'s floor.
        case lowSystemMemory

        /// This process's footprint has reached or passed its own budget, which means the
        /// reservation ledger is under-counting what the run actually holds.
        case footprintOverBudget

        /// A single reservation is larger than the entire budget, so it was admitted
        /// ungated.  Either an op's multiplier or `maxMatMemoryFraction` is wrong, and
        /// until one of them changes this run has no memory gating for that op.
        case oversizedReservation

        /// `Config.set(imageInfo:)` never ran, so every op reserves zero bytes and the
        /// memory gating is inert.  This shipped in 0.11.1 and is exactly what got a
        /// user's cli OOM-killed, so it is worth a user-visible warning and not only the
        /// `Log.e` in `FrameGraphBuilder`.
        case memoryGatingDisabled

        /// A previous run of star ended without cleaning up after itself.  Posted at
        /// startup from a `RunMarker` left behind by the run that died.
        case previousRunDied

        /// The previous run died while a GPU (Metal) merge was in flight, so GPU merge has been
        /// turned off for this session.  Posted right after `previousRunDied`.
        case gpuMergeTurnedOff

        /// The GPU reported a device error (or stopped answering) during this run, so the
        /// rest of it merges on the CPU.  Nothing is saved: the next run tries the GPU again.
        /// Unlike `gpuMergeTurnedOff`, on which clients turn the setting itself off.
        case gpuMergeFailed

        /// star could not write an output frame — almost always a full disk or an output
        /// folder it cannot write to.  Distinct from every other kind here in that it is
        /// about the user's actual product going missing rather than about the machine.
        case outputWriteFailed

        /// The output volume does not obviously have room for what this run will produce.
        /// An estimate, posted before the run starts.
        case lowDiskSpace

        /// A setting that feeds a cached stage changed since this sequence was processed,
        /// so star is rebuilding that stage — and, where keypoints are involved, throwing
        /// away the stored alignment and the frames rendered from it.  Worth telling the
        /// user about because it is the one kind here that discards work they can see:
        /// output frames that existed a moment ago are now going to be re-rendered.
        case artifactsInvalidated

        /// Most of a moving sequence's neighbour pairs produced no ground homography, so
        /// most frames merge their ground unwarped and whatever moved across it stays in
        /// the output.  The run still finishes and everything above the horizon is
        /// unaffected, which is why this is a `warning` and not a `critical` — but it is
        /// the one condition here a user could otherwise only discover by looking at the
        /// finished ground and wondering why it is dirty.
        case groundAlignmentFailed

        /// Finishing a frame — loading its outliers, assembling and writing its image —
        /// threw, or quietly produced an image with no removal applied.  The frame's
        /// output is then missing or still has the airplanes in it, which nothing else
        /// would tell the user: a failed save used to reach only the log.
        case frameFinishFailed

        /// A frame had no neighbouring frame it could be aligned and merged with, so its own
        /// pixels were kept, airplanes and all, and it was saved as finished.  Posted once a
        /// run (`UnalignedFrames`).  A merge that *broke* is `frameFinishFailed` instead.
        case nothingToAlign

        /// A frame had more separate blobs after detection than outlier-group ids can hold
        /// (`BlobIdLimit.maxGroups`), so only the largest were kept.  About the footage
        /// (bad alignment, heavy cloud), not the machine.
        case tooManyBlobs

        /// The user's keep/remove choices or painted slices for a frame could not be
        /// written.  They are still in memory and are retried on the next edit or save.
        case decisionsSaveFailed

        /// Fewer frames came out of a video than it says it has, or ffmpeg reported errors
        /// decoding it: a damaged or incomplete file.  The frames that did come out are kept.
        case videoImportedShort

        /// A video has a variable frame rate. Its frames are given one length each, at the average rate.
        case videoTimingEvened

        /// A computed alignment could not be written to `homography.db`. The run uses it
        /// anyway, but a later run has to compute it again.
        case homographySaveFailed

        /// The settings (config.json) could not be written, so what the user changed will be gone
        /// the next time the sequence is opened.
        case settingsSaveFailed
    }

    /// How bad it is.  `critical` means "this run is in real danger of being killed";
    /// clients are expected to put it somewhere the user cannot miss.
    public enum Severity: String, Sendable, Codable, Comparable {
        case warning
        case critical

        private var rank: Int {
            switch self {
            case .warning:  return 0
            case .critical: return 1
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    public let kind: Kind
    public let severity: Severity

    /// What happened, in a sentence a user can read.  No log prefixes, no actor names —
    /// this goes into an `NSAlert` and onto a terminal.
    public let message: String

    /// What the user can do about it, when there is something.  Kept separate from
    /// `message` so a client can render it differently (or, in a cramped banner, not at
    /// all) without having to split a string.
    public let suggestion: String?

    public let time: Date

    public init(kind: Kind,
                severity: Severity,
                message: String,
                suggestion: String? = nil,
                time: Date = Date())
    {
        self.kind = kind
        self.severity = severity
        self.message = message
        self.suggestion = suggestion
        self.time = time
    }

    /// A short heading, for a client that shows warnings in a titled box.  Here rather than
    /// in each client so the gui and any future UI cannot end up calling the same condition
    /// two different things.
    public var title: String {
        switch kind {
        case .memoryPressure:        return localized("warning.title.memory_pressure")
        case .lowSystemMemory:       return localized("warning.title.low_system_memory")
        case .footprintOverBudget:   return localized("warning.title.footprint_over_budget")
        case .oversizedReservation:  return localized("warning.title.oversized_reservation")
        case .memoryGatingDisabled:  return localized("warning.title.memory_gating_disabled")
        case .previousRunDied:       return localized("warning.title.previous_run_died")
        case .gpuMergeTurnedOff:     return localized("warning.title.gpu_merge_turned_off")
        case .gpuMergeFailed:        return localized("warning.title.gpu_merge_turned_off")
        case .outputWriteFailed:     return localized("warning.title.output_write_failed")
        case .lowDiskSpace:          return localized("warning.title.low_disk_space")
        case .artifactsInvalidated:  return localized("warning.title.artifacts_invalidated")
        case .groundAlignmentFailed: return localized("warning.title.ground_alignment_failed")
        case .frameFinishFailed:     return localized("warning.title.frame_finish_failed")
        case .tooManyBlobs:          return localized("warning.title.too_many_blobs")
        case .decisionsSaveFailed,
             .settingsSaveFailed:    return localized("warning.title.decisions_save_failed")
        case .videoImportedShort:    return localized("warning.title.video_imported_short")
        case .videoTimingEvened:     return localized("warning.title.video_timing_evened")
        case .nothingToAlign:        return localized("warning.title.nothing_to_align")
        case .homographySaveFailed:  return localized("warning.title.output_write_failed")
        }
    }

    /// Whether this describes a state of the machine that passes on its own, as opposed to a
    /// fact about the run that stays true.
    ///
    /// A client showing warnings in a banner needs the difference.  "The system is asking
    /// applications to give memory back" is stale a minute after it stops being true, and a
    /// banner still asserting it is worse than no banner — whereas "star could not write its
    /// output" is exactly as true an hour later, and a banner that took itself down would be
    /// hiding it.  So the first kind is shown for a while and the second until dismissed.
    ///
    /// The three passing ones are the machine-state signals `MemoryMonitor` samples while it
    /// is gating admissions; everything else is posted once, about something that happened.
    public var describesAPassingCondition: Bool {
        switch kind {
        case .memoryPressure, .lowSystemMemory, .footprintOverBudget:
            return true
        case .oversizedReservation, .memoryGatingDisabled, .previousRunDied,
             .gpuMergeTurnedOff,
             .gpuMergeFailed,
             .outputWriteFailed, .lowDiskSpace, .artifactsInvalidated,
             .groundAlignmentFailed, .frameFinishFailed, .tooManyBlobs, .decisionsSaveFailed,
             .videoImportedShort,
             .videoTimingEvened,
             .settingsSaveFailed,
             .nothingToAlign, .homographySaveFailed:
            return false
        }
    }

    /// `message` and `suggestion` as one line, for a log or a terminal.
    public var oneLineDescription: String {
        if let suggestion {
            return "\(message) \(suggestion)"
        }
        return message
    }
}

extension StarWarning {
    /// The GPU gave up mid-run: see `Kind.gpuMergeFailed`.
    static var gpuMergeFailed: StarWarning {
        StarWarning(kind: .gpuMergeFailed,
                    severity: .warning,
                    message: localized("warning.gpu_merge_failed.message"),
                    suggestion: localized("warning.gpu_merge_failed.suggestion"))
    }

    /// Posts `gpuMergeFailed` when the GPU layer turns merging off, which it does once a run.
    static func installGPUMergeFailureWarning() {
        GPUOps.setMergeTurnedOffHandler {
            Task { await StarWarnings.shared.post(.gpuMergeFailed) }
        }
    }

    /// A video that came in short or with decode errors: see `Kind.videoImportedShort`.
    static func videoImportedShort(video: String, imported: Int, expected: Int) -> StarWarning {
        StarWarning(kind: .videoImportedShort,
                    severity: .warning,
                    message: localized("warning.video_imported_short.message", video, imported, expected))
    }

    /// A variable-rate video: see `Kind.videoTimingEvened`.
    static func videoTimingEvened(video: String, frameRate: FrameRate) -> StarWarning {
        StarWarning(kind: .videoTimingEvened,
                    severity: .warning,
                    message: localized("warning.video_timing_evened.message", video,
                                       String(format: "%.4g", frameRate.rawValue)))
    }

    /// A frame with more blobs than outlier ids: see `Kind.tooManyBlobs`.
    static func tooManyBlobs(frameIndex: Int, found: Int, kept: Int) -> StarWarning {
        StarWarning(kind: .tooManyBlobs,
                    severity: .warning,
                    message: localized("warning.too_many_blobs.message", frameIndex, found, kept),
                    suggestion: localized("warning.too_many_blobs.suggestion"))
    }

    /// A frame kept its own pixels for want of a usable neighbour: see `Kind.nothingToAlign`.
    static func nothingToAlign(frameIndex: Int) -> StarWarning {
        StarWarning(kind: .nothingToAlign,
                    severity: .warning,
                    message: localized("warning.nothing_to_align.message", frameIndex))
    }

    /// The user's decisions or slices for a frame were not saved: see `Kind.decisionsSaveFailed`.
    static func decisionsSaveFailed(frameIndex: Int, reason: String) -> StarWarning {
        StarWarning(kind: .decisionsSaveFailed,
                    severity: .warning,
                    message: localized("warning.decisions_save_failed.message", frameIndex, reason),
                    suggestion: localized("warning.decisions_save_failed.suggestion"))
    }

    /// Alignment results are not being stored: see `Kind.homographySaveFailed`.
    static func homographySaveFailed(frameIndex: Int, reason: String) -> StarWarning {
        StarWarning(kind: .homographySaveFailed,
                    severity: .warning,
                    message: localized("warning.homography_save_failed.message", frameIndex, reason))
    }

    /// The settings were not saved: see `Kind.settingsSaveFailed`.
    static func settingsSaveFailed(reason: String) -> StarWarning {
        StarWarning(kind: .settingsSaveFailed,
                    severity: .warning,
                    message: localized("warning.settings_save_failed.message", reason))
    }

    /// A frame whose finishing failed or was skipped: see `Kind.frameFinishFailed`.
    static func frameFinishFailed(frameIndex: Int, reason: String) -> StarWarning {
        StarWarning(kind: .frameFinishFailed,
                    severity: .warning,
                    message: localized("warning.frame_finish_failed.message", frameIndex, reason),
                    suggestion: localized("warning.frame_finish_failed.suggestion"))
    }
}

/// A device error turns GPU merge off until the next run (`Kind.gpuMergeFailed`). The
/// clients call `start()` where a run starts, beside `OutputWriteFailures`.
public enum GPUMergeRun {
    public static func start() { GPUOps.startRun() }
}

/// Posts `Kind.nothingToAlign` for the first frame of a run that needs it, and no other: a
/// sequence with no usable neighbours has that for every frame.  The clients `reset()` it
/// where a run starts, beside `OutputWriteFailures`.
public actor UnalignedFrames {

    public static let shared = UnalignedFrames()

    private var warned = false

    public func report(frameIndex: Int) async {
        guard !warned else { return }
        warned = true
        await StarWarnings.shared.post(.nothingToAlign(frameIndex: frameIndex))
    }

    public func reset() {
        warned = false
    }
}

/// Where warnings are posted, and the one place a client installs a handler for them.
///
/// A global relay rather than a value threaded through the pipeline because the things
/// that notice these conditions are themselves process-wide singletons —
/// `MemoryMonitor.shared` and `frameGraphBuilder` — and plumbing a callback down to them
/// from three different clients meant three different chains that could each break
/// separately.  Clients set `Callbacks.warningCallback` and call
/// `Callbacks.installWarningHandler()`; everything that notices something calls `post`.
///
/// Note the asymmetry with `Log`: warnings are *also* logged here (once per delivery), so a source never has
/// to do both.  A warning is a superset of a log line, not an alternative to one.
public actor StarWarnings {

    public static let shared = StarWarnings()

    /// Installed by whichever client is running.  Nil in tests and in the standalone
    /// tools, where logging alone is the right behaviour.
    private var handler: (@Sendable (StarWarning) -> Void)?

    /// When each kind was last delivered.  The conditions behind these warnings are
    /// sampled repeatedly — `realityBlock()` is evaluated on every drain pass, twice a
    /// second while anything is queued — so without this the user would get the same
    /// sentence hundreds of times for one episode.
    private var lastDelivery: [StarWarning.Kind: Date] = [:]

    /// The severity last delivered per kind, so an escalation is never suppressed.  A
    /// condition that goes from `warning` to `critical` is new information even inside
    /// the dedup window.
    private var lastSeverity: [StarWarning.Kind: StarWarning.Severity] = [:]

    /// How long the same kind stays suppressed.  Long enough that a flapping condition
    /// reads as one episode, short enough that a genuinely worsening run keeps saying so.
    private var minimumInterval: TimeInterval = 30

    /// The most recent warning delivered, whatever its kind.  Read by `RunMarkerStore` so
    /// the breadcrumb carries the last thing star noticed before it died — which is the
    /// difference between "the run stopped" and "the run stopped while the OS was
    /// reporting memory pressure".
    private var mostRecent: StarWarning?

    public func set(handler: (@Sendable (StarWarning) -> Void)?) {
        self.handler = handler
    }

    /// Exposed for tests, which would otherwise have to wait out `minimumInterval`.
    public func setMinimumInterval(_ interval: TimeInterval) {
        self.minimumInterval = max(0, interval)
    }

    public func latest() -> StarWarning? { mostRecent }

    /// Where log lines go.  `Log` in production; a test swaps it to count what was written.
    /// Takes whether the line is critical, so the level is chosen where the line is written.
    typealias LogSink = @Sendable (_ critical: Bool, _ line: String) -> Void
    private var logSink: LogSink = { critical, line in
        if critical { Log.e(line) } else { Log.w(line) }
    }

    /// Exposed for tests.
    func set(logSink: @escaping LogSink) {
        self.logSink = logSink
    }

    /// How many posts of each kind the dedup has swallowed since that kind was last
    /// delivered, so the next delivery can say what the log did not.
    private var suppressedCount: [StarWarning.Kind: Int] = [:]

    /// Report a condition.  Delivered to the client handler and logged, unless an
    /// equally-or-less severe warning of the same kind was delivered recently.
    ///
    /// A suppressed post is not logged: a gate re-evaluated twice a second per waiter
    /// otherwise wrote the same line thousands of times a second (about 90,000 lines in one
    /// CI smoke test).  Instead the delivery that ends the suppression logs a single line
    /// with how many were swallowed.
    ///
    /// Returns whether it was delivered, which is what the tests assert on.
    @discardableResult
    public func post(_ warning: StarWarning) -> Bool {
        if let previous = lastDelivery[warning.kind],
           // either way round: posts from separate tasks can arrive out of the order they
           // were stamped in, and an interval of zero must still deliver the older one
           abs(warning.time.timeIntervalSince(previous)) < minimumInterval,
           let seen = lastSeverity[warning.kind],
           warning.severity <= seen
        {
            suppressedCount[warning.kind, default: 0] += 1
            return false
        }

        let critical = warning.severity == .critical
        logSink(critical, "WARNING[\(warning.kind.rawValue)]: \(warning.oneLineDescription)")
        if let suppressed = suppressedCount.removeValue(forKey: warning.kind), suppressed > 0 {
            Log.d("WARNING[\(warning.kind.rawValue)]: \(suppressed) repeats suppressed " +
                  "since the previous one was shown")
        }

        lastDelivery[warning.kind] = warning.time
        lastSeverity[warning.kind] = warning.severity
        mostRecent = warning

        handler?(warning)
        return true
    }

    /// Forget the dedup state.  For tests, and for a client that starts a new run inside
    /// one process — the gui, where the warnings from the sequence you just closed should
    /// not suppress the same warning about the one you just opened.
    public func reset() {
        lastDelivery = [:]
        lastSeverity = [:]
        suppressedCount = [:]
        mostRecent = nil
    }
}
