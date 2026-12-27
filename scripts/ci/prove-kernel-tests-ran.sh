#!/usr/bin/env bash
# Proves a swift test log of StarCppBridgeTests ran the x86-64-only kernel tests (exact SIMD warp and
# remap, AVX2 exact median).  They skip, which XCTest counts as a pass, on a machine without the kernels.
#
#   scripts/ci/prove-kernel-tests-ran.sh <log>
#
# Fails when a test listed below did not pass, or when any test skipped for want of an exact kernel
# (which also catches a new test that is not listed yet).  Reads both XCTest line formats.
set -u
if [ $# -ne 1 ]; then
    echo "usage: $0 <log>" >&2
    exit 2
fi
log=$1
[ -f "$log" ] || { echo "::error::no test log at $log"; exit 1; }
red=0
for t in \
    ExactWarpEquivalenceTests.testTheExactWarpReturnsOpenCVsBytes \
    ExactWarpEquivalenceTests.testAnAlignedMergeIsTheSameWithTheExactWarp \
    ExactWarpEquivalenceTests.testABandOfTheMergeIsTheRowsOfTheWholeMerge \
    CloudAwareMergeTests.testTheExactRemapMakesTheSameMerge \
    MedianKernelEquivalenceTests.testExactKernelReturnsTheReferenceKernelsBytes \
    MedianKernelEquivalenceTests.testWideRowsWithEdgeHolesMatchTheReferenceKernel; do
    class=${t%.*}
    name=${t#*.}
    # "Test Case 'Class.test' passed" (Linux) or "Test Case '-[Module.Class test]' passed" (macOS)
    if ! grep -Eq "Test Case '(-\[)?([A-Za-z]+\.)?${class}[. ]${name}\]?' passed" "$log"; then
        echo "::error::kernel test $t did not pass in $log (skipped, failed or not run)"
        red=1
    fi
done
if grep -E "Test skipped.*no exact " "$log"; then
    echo "::error::tests skipped in $log because this machine has no exact kernel"
    red=1
fi
[ "$red" -eq 0 ] && echo "the exact-warp and AVX2 median tests ran and passed"
exit "$red"
