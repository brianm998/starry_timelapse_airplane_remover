# 1761 — GPU pyramid test on Apple silicon

Task #1994. Status: not diagnosed; no code change.

Known from docs/decisions/1129: on node marmot (Apple silicon, 2026-12-06) `test-StarCpp` ran 261 tests with one
failure, `testGPUPyramidAgreesWithTheReferencePyramid`, 487 of 501 matched, bar 490. The class (SIFT 1.5 px or AKAZE
0.5 px) was not recorded.

The development machine is Intel, where both tests skip. A round that added `DIAG1994` prints to both tests and dropped
`remote = false` did not produce a diagnosis: the node run ended with `.build/test-StarCpp.xml` not written, and the
unmatched-keypoint output was not returned. Without a node run of the failing test there is no machine/class/unmatched
list, no determinism check and no basis for a fix or a measured bar, so none is made here.

Decision: the diagnostic prints are removed and `remote = false` stays on `test-StarCpp` (the fix is not proven on a
node). `test-StarCpp-qos` stays local. Next step: run the two pyramid tests on marmot with the per-keypoint prints
(reference-only, GPU-only, nearest distance, octave/size), five times, and read the output directly.
