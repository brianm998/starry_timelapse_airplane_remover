# 2491 — Synchronize the watchdog fake's Hello with the client request

The old fake emitted response ID 1 at process launch. `StdioConnection` dispatches unary responses through its pending call map, so a reply could be discarded if it arrived before `sendUnary` registered the Hello waiter. That explains the startup timeout in the saved Ubuntu failure.

Use POSIX `dd` to read one byte into a marker file in the Hello-answering fake. Emit the framed reply only when the file is nonempty. `sendUnary` registers the waiter before enqueueing the request and the writer writes bytes after dequeueing it, so observing a single byte establishes the required ordering even when the byte is NUL.

Both fake modes install the TERM trap and publish the PID first, then replace the shell with `sleep` after the optional Hello exchange. The same PID ignores TERM and holds the pipes, with no long-lived child to keep them open after it dies. Both modes remain silent on subsequent requests, and fixture teardown force-kills a surviving PID.

Keep startup and shutdown separately bounded. The shutdown test's ten seconds allow for the two-second RPC timeout, the 300 ms TERM grace, and up to two seconds for forced reap, with scheduling margin. See [stage s2716](../stages/s2716.md) for verification status.
