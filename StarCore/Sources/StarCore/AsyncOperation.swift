import Foundation
import StarCoreC
import logging

/// Set to sample each operation's actual peak memory and log it against what the op
/// reserved. Off by default: it spawns one polling task per operation.
///
/// This exists so the per-op multipliers in `Config` can be derived from measurement
/// rather than guessed. Run with concurrency 1 (`--num-concurrent-renders 1`) so the
/// process-wide footprint delta is attributable to a single op, and read the
/// `actual/reserved` ratios out of the log.
public nonisolated(unsafe) var logOperationMemory = false

open class AsyncOperation: Operation, @unchecked Sendable {

    internal enum State: String {
        case ready
        case executing
        case finished

        var keyPath: String { "is" + rawValue.capitalized }
    }

    private let stateLock = NSLock()

    internal let type: OperationType

    /// Bytes of memory budget to reserve before this op's heavy work begins.
    /// Computed as `rawImageBytes × type.memoryMultiplier` at init time.
    /// Zero means no reservation is made (op is considered low-memory).
    public let estimatedMemoryBytes: UInt64

    /// The live Task for this operation.  Assigned by `start()`.
    public var task: Task<Void, Never>? {
        taskLock.lock()
        defer { taskLock.unlock() }
        return _task
    }

    private let taskLock = NSLock()
    private var _task: Task<Void, Never>?

    /// Stores the task under the lock. If `cancel()` already ran, cancels it.
    /// Never calls out while holding the lock.
    internal func storeTask(_ newTask: Task<Void, Never>) {
        taskLock.lock()
        _task = newTask
        let cancelled = isCancelled
        taskLock.unlock()
        if cancelled { newTask.cancel() }
    }

    private var _state: State = .ready

    private var state: State {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _state
        }
        set {
            // Capture old key path BEFORE the assignment so both will/did
            // notifications fire for the correct (old vs new) KVO keys.
            // Reading state.keyPath after _state = newValue would yield the
            // new key for both calls, leaving the old key's didChange unsent
            // and breaking OperationQueue's concurrent-slot tracking.
            let oldKeyPath = state.keyPath
            let newKeyPath = newValue.keyPath

            willChangeValue(forKey: newKeyPath)
            willChangeValue(forKey: oldKeyPath)

            stateLock.lock()
            _state = newValue
            stateLock.unlock()

            didChangeValue(forKey: oldKeyPath)
            didChangeValue(forKey: newKeyPath)
        }
    }

    /// - Parameters:
    ///   - type: The operation type, which provides the default memory multiplier.
    ///   - rawImageBytes: Bytes in one uncompressed source frame.
    ///     Pass `Config.imageWidth × imageHeight × imageBytesPerPixel`.
    ///     Zero (the default) disables memory reservation for this op.
    ///   - memoryMultiplier: Override for the per-type default multiplier.
    ///     Pass `UInt64(config.keypointMemoryMultiplier)` etc. to use config-driven values.
    public init(for type: OperationType, rawImageBytes: UInt64 = 0, memoryMultiplier: UInt64? = nil) {
        self.type = type
        self.estimatedMemoryBytes = rawImageBytes * (memoryMultiplier ?? type.memoryMultiplier)
        Task { @MainActor in
            frameGraphViewModel.queuedOperation(ofType: type)
        }
    }

    override public var isReady: Bool {
        super.isReady && state == .ready
    }

    override public var isExecuting: Bool {
        state == .executing
    }

    override public var isFinished: Bool {
        state == .finished
    }

    override public var isAsynchronous: Bool {
        true
    }

    override public func cancel() {
        super.cancel()
        task?.cancel()  // getter reads under the lock; cancel happens outside it
    }

    override public func start() {
        if isCancelled {
            finish()
            return
        }

        state = .executing
        Task { @MainActor in
            frameGraphViewModel.runningOperation(ofType: type)
        }

        let memBytes = estimatedMemoryBytes
        let newTask = Task {
            // Cheapest possible exit, ahead of both the concurrency gate and the
            // reservation.  See `hasWorkToDo()` for why the order matters.
            guard await self.hasWorkToDo() else {
                Log.d("\(self.name ?? "\(self.type)") has nothing to do, skipping")
                await self.willFinish()
                self.finish()
                return
            }

            // Op-type-specific concurrency gate (the keypoint limiter, today).
            //
            // Ahead of the reservation on purpose: an op parked here holds no memory
            // budget.  Reserving first would have a queue full of waiting keypoint ops
            // sitting on gigabytes of reservation that nothing is using, starving every
            // other op type of budget.
            //
            // Also note where this is *not*: gating readiness instead of execution is
            // what wedged the keypoint phase — see `KeypointLimiter`.
            await self.acquireExecutionSlot()

            // Stop must stop: an op cancelled while parked for a slot does no work.
            if self.isCancelled || Task.isCancelled {
                Log.d("\(self.name ?? "\(self.type)") cancelled while waiting for a slot")
                await self.releaseExecutionSlot()
                self.finish()
                return
            }

            // Reserve memory budget so the scheduler doesn't start more ops
            // than RAM can support.
            var granted = true
            if memBytes > 0 {
                granted = await MemoryMonitor.shared.reserve(bytes: memBytes)
            }

            // Cancelled while parked for memory (not granted), or granted just as the
            // cancel landed: give back whatever was granted and skip the work.
            if !granted || self.isCancelled || Task.isCancelled {
                Log.d("\(self.name ?? "\(self.type)") cancelled while waiting for memory")
                if granted && memBytes > 0 {
                    await MemoryMonitor.shared.release(bytes: memBytes)
                }
                await self.releaseExecutionSlot()
                self.finish()
                return
            }

            let probe = logOperationMemory ? MemoryProbe(type: self.type,
                                                         name: self.name,
                                                         reserved: memBytes)
                                           : nil
            await self.asyncExecute()
            OperationThroughput.record(self.type)
            await probe?.finish()

            // Release reservation, then mark complete so the queue can start
            // the next operation.
            if memBytes > 0 {
                await MemoryMonitor.shared.release(bytes: memBytes)
            }
            await self.releaseExecutionSlot()
            await self.willFinish()
            self.finish()
        }
        storeTask(newTask)
    }

    /// Subclasses implement their async work here.  No need to call `finish()`
    /// or manage the `task` property — `start()` handles both.
    open func asyncExecute() async {
        fatalError("Subclasses must implement asyncExecute()")
    }

    /// Asked once, before this op takes a concurrency slot or reserves any memory
    /// budget.  Returning false finishes the op immediately: no
    /// `acquireExecutionSlot()`, no `MemoryMonitor.reserve(bytes:)`, no
    /// `asyncExecute()`.
    ///
    /// This has to be answerable *cheaply* — a `stat` of the artifact this op would
    /// produce, not a load of it — because the point is to avoid paying for the op at
    /// all.  `FrameGraphBuilder` asks the same question before it builds the op, so in
    /// the normal case a no-op op is never even queued; this is the backstop for the
    /// ops it does build, and for anything that enqueues an op directly.
    ///
    /// Worth having a backstop at all because `start()` reserves *before* the work
    /// begins, so an op that turns out to have nothing to do still pays full price for
    /// it.  A `KeypointOp` reserves `keypointMemoryMultiplier` × the working frame —
    /// 7.2GB at 6000×4000 with the default 50 — to then discover in 45ms that its
    /// feature file was already on disk.  Across a re-run of a long sequence that
    /// reservation, not the work, is what sets the pace: throughput collapses to
    /// `budget / 7.2GB` ops at a time no matter how little there is to do.
    ///
    /// Default: true, so an op that does not override this behaves exactly as before.
    open func hasWorkToDo() async -> Bool { true }

    /// Awaited before this op reserves memory or does any work.  Override to gate a
    /// class of ops on something narrower than the queue's own concurrency limit.
    ///
    /// Every call is balanced by exactly one `releaseExecutionSlot()`, so an override
    /// may take a slot unconditionally.  Default: no gate.
    open func acquireExecutionSlot() async {}

    /// Balances `acquireExecutionSlot()`.  Default: nothing to release.
    open func releaseExecutionSlot() async {}

    /// Awaited before an op that ran, or had nothing to do, is marked finished, so anything waiting
    /// on it sees what this did.  Not called for a cancelled op that never started its work.
    open func willFinish() async {}

    public func finish() {
        state = .finished
        Task { @MainActor in
            frameGraphViewModel.doneWithOperation(ofType: type)
        }
    }
}
