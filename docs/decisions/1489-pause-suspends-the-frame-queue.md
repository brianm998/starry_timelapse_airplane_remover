# 1489 — Pause suspends the frame queue

Task #1507.

## Decision

1. Pause is `OperationQueue.isSuspended` on `FrameGraphBuilder.queue` alone. The queue is the only record of the builder's
   pause. Previews and the waits on a video's extracted frames carry on.
2. `pause()`, `resume()` and `isPaused` are `nonisolated`, so `stard`'s `Session` changes its own flag and the queue without
   suspending in between, and a stop or a completion cannot land between the two.
3. A cancel (and an alignment abort, which cancels from inside the graph) clears the pause: a suspended queue never lets
   go of its cancelled operations.
4. A build clears a pause on entry, not at the enqueue, so a pause asked for during graph construction holds. `stard`
   passes `resumingPause: false`, because its pause can arrive before the build has been entered.

## Consequences

Operations that had started and are waiting at a memory, CPU or disk gate still proceed, and are counted as running. A
paused run holds no gate once those finish, so the stall watch has nothing to report and was not changed.
