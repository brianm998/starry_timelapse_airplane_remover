import Foundation

/// The merge ops built for one frame.  A merge reads the outlier groups of its own frame and of both
/// neighbours, so `FrameOutlierProcessor.releaseOutlierGroups()` refuses while one of the three has
/// a merge queued or running.  The ops are held weakly: one dropped without ever being enqueued (a
/// build cancelled before it got that far) holds nothing.
final class PendingMerges: @unchecked Sendable {
    private struct Entry { weak var op: Operation? }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func add(_ op: Operation) {
        lock.lock(); defer { lock.unlock() }
        entries.append(Entry(op: op))
    }

    /// A merge that has done its work, though its operation is not finished yet.
    func remove(_ op: Operation) {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.op === op }
    }

    /// Whether any of these merges still has its work to do: not finished, and not cancelled before it started.
    var isPending: Bool {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.op?.isFinished ?? true }
        return entries.contains { entry in
            guard let op = entry.op else { return false }
            return !op.isCancelled || op.isExecuting
        }
    }
}

/// Set by a client while it is showing a frame's outlier groups, so that a run does not release them
/// from under it.  Read and written without an actor hop.
final class OutlierGroupsHold: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false

    var isHeld: Bool {
        get { lock.lock(); defer { lock.unlock() }; return held }
        set { lock.lock(); defer { lock.unlock() }; held = newValue }
    }
}
