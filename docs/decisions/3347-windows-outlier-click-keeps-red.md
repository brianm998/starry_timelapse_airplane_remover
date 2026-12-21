# 3347: Guard FrameViewModel against stale loads; make the red name itself

Decision: fix the one race that the code shows (a load started before a click can overwrite it), and add
diagnostics rather than changing the daemon's save path on a guess. Evidence: the log has the click, a
`status.keep` stuck at "0 will keep", and a single failed save after it; it does not show whether the
click reached the daemon. Proof is the Windows ui shard on CI.
