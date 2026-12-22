# The daemon delivers events and applies changes in order

One task per StarCore callback and one per request let the later of two overtake the earlier: a finished frame could stay "not
complete" in the client, and the older of two quick changes could win.

- Each `Session` queues its callbacks in one stream with one consumer, and sends every frame's state again before a run ends.
- The dispatcher takes envelopes in arrival order. Methods that change something run one at a time per session (`RequestLane`);
  pause and resume have a line of their own; reads, streams, opens, exports and `Processing.Cancel` never wait.
- A handler gives up its turn before long work that changes nothing (a render, following a run to its end).
- A Stop marks the requests that arrived before it, so a queued start begins no run. No change waits for a run to end, so the
  line cannot deadlock against a Stop.
- Read-change-write of the config goes through `ConfigManager.mutate`.
