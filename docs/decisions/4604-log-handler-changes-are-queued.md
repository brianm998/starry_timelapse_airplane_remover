# Log handler changes are queued with the lines

- A handler sees every line logged after `Log.add`, up to `Log.removeHandler`, and none logged outside that.
- Both calls are entries in `LogQueue`, so they take effect in call order. Behind a backlog, a change (a new
  level in the daemon, say) waits for the lines already queued.
- A handler replaced by a later `add` for the same output still gets the lines logged before that `add`.
- `LogGremlin`'s actor `add` and `removeHandler` stay immediate; only `Log.*` callers are ordered.
