# 3793: A cancelled gate waiter is refused, not let through

Decision: `ResizableGate.acquire()` answers false for a task cancelled before or while waiting: no slot, no
`release()`. It used to grant one over the width, on the assumption that callers then did nothing; none did.

`NativeWork` and `IOWork` have two forms. `runUnlessCancelled` (and the throwing `run`) throw
`CancellationError` without running the work; full-size decodes, merges, warps and writes use it. The
non-throwing `run` still runs, but in its turn and within the width: it is for short items, work shared
between callers, and callers that would turn a missing result into a wrong one (the Hough blob connector,
the running horizon accumulator, keypoint file writes of work already done).

A shared image load (`ImageCache`) is cancelled only when every caller waiting on it has been.

Consequence: a cancelled task can now see work refused partway. Code that catches errors or uses `try?`
around a load, save or heavy call must not write a result made without it, or report the cancel as a failure.
