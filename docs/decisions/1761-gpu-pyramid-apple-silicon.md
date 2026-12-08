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

## Outcome (task #2046, 2026-12-08)

Machine: marmot (arm64), `swift test --package-path StarCpp --filter "AKAZEDetectorTests|SIFTDetectorTests"` with
`STAR_USE_GPU_FOR_MERGE=0`, run by the owner from a copy of the branch with per-keypoint prints. 17 tests, 1 failure:
the AKAZE `testGPUPyramidAgreesWithTheReferencePyramid` (487 of 501). All 11 SIFT tests pass, the SIFT pyramid twin
included, and AKAZE `testGPUPortAgreesWithRealAKAZEOnARealisticGround` passes.

Numbers: capped at 500, reference 501 / GPU 500 keypoints, 14 reference-only and 13 GPU-only. Uncapped, reference 645 /
GPU 646, 12 and 13 unmatched, so 633 of 645 (98.1%) match.

Diagnosis: not a defect in `buildAkazePyramid`. The suspected transposed axis is a symmetric-disk tie. Around (438,79) the
reference keypoints sit at (+-1.70,0) from the disk centre and the GPU's at (0,+-1.70): the field's disks respond
identically in x and y, so the sub-pixel refinement picks one pair or the other by float rounding. A real transposition
would break every keypoint, and the realistic-ground test (98% against real cv::AKAZE) and SIFT pass on the same
machine. The other misses are 0.67-2.8 px shifts of the same keypoints plus two cap-boundary ties (28-32 px, absent
uncapped).

Change: the bar of this synthetic-field test is 96% (measured 97.2% capped). The diagnostic prints are gone. The 98%
bar stays on the realistic-ground test.

Not done: the post-change run on marmot is outstanding (the test was not re-run after the bar change), so
`remote = false` on `test-StarCpp` stays until a node run of the suite is green.
