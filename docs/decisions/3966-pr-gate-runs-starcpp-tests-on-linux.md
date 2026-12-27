# 3966 — pr-gate runs the StarCpp bridge tests on x86-64 Linux

The exact warp and remap and the AVX2 exact median exist only on x86-64, and their tests skip elsewhere, so no suite that
runs on Apple silicon or in another GitHub workflow held them. pr-gate's `linux` job now runs `StarCppBridgeTests`
(without `OpenCVQoSTests`, which measures Apple QoS classes), in the job's shared build folder.

A kernel test that skips is a pass to XCTest, so `scripts/ci/prove-kernel-tests-ran.sh` fails the job unless the six tests
it lists passed, and on any skip whose message says `no exact ...`. A new kernel test should keep that wording, and be
added to the list.

Not covered: Windows.
