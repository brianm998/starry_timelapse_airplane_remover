# 1761 — GPU pyramid test on Apple silicon

Task #1994. Status: diagnosis in progress.

The development machine is Intel, where `GPUCapability.isAvailable()` is false and both
`testGPUPyramidAgreesWithTheReferencePyramid` tests skip, and `run_check` in the develop step does not select
`test-StarCpp` (level t1). So the first round adds `DIAG1994` output (every reference-only and GPU-only keypoint, with its
nearest neighbour distance, and the counts) to the SIFT and AKAZE tests and drops `remote = false` from `test-StarCpp`,
so the test step runs it on node marmot. The next round records here the machine, the failing class, the unmatched
keypoints, whether the result repeats, and the decision (fix or measured bar).

`remote = false` stays dropped only if the node run is green; otherwise it is restored.
