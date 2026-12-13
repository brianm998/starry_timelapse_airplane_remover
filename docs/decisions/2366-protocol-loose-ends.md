# 2366 — protocol loose ends

## Problem
A call registering in `closeWith`'s window hung for ever; stard dropped undecodable envelopes silently, leaving the client waiting; stard's outbound queue was unbounded when the client stopped reading.

## Decision
- Client: close the channel first, then fail and clear pending entries; after registering, check `closedFlag`.
- stard: an undecodable envelope ends the read loop like EOF (the client already does the same on desync).
- stard: only `io_progress`, `step_progress` and `OpenProgress.progress` are droppable, above 1024 queued envelopes; everything else is always queued.
