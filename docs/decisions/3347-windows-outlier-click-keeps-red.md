# 3347: Guard FrameViewModel against stale loads; make the red name itself

Decision: fix the one race that the code shows (a load started before a click can overwrite it), and add
diagnostics rather than changing the daemon's save path on a guess. Evidence: the log has the click, a
`status.keep` stuck at "0 will keep", and a single failed save after it; it does not show whether the
click reached the daemon. Proof is the Windows ui shard on CI.

Correction: the log's semantics dump does show why. The "Could Not Write Output" dialog was up and swallowed
the click, and the failed save was Remove All's delayed save, not the click's. So the daemon's write path is
changed after all: the atomic write's rename is retried for up to about 2 s, and `stard` now routes C++ log
messages (`setupKHTLogging()`). That the rename failed on a Windows sharing violation is inferred, not proven.
