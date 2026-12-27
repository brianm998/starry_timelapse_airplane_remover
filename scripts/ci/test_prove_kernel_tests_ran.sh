#!/usr/bin/env bash
# Tests scripts/ci/prove-kernel-tests-ran.sh on fixture logs: all passed (both line formats), one skipped,
# one missing, an unlisted test skipped for want of a kernel, no log.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
check() { # name expected-exit log
    out=$("$here/prove-kernel-tests-ran.sh" "$3" 2>&1); rc=$?
    if [ "$rc" -ne "$2" ]; then echo "FAIL $1: exit $rc, want $2: $out"; fail=1; else echo "ok   $1"; fi
}
tests="ExactWarpEquivalenceTests.testTheExactWarpReturnsOpenCVsBytes
ExactWarpEquivalenceTests.testAnAlignedMergeIsTheSameWithTheExactWarp
ExactWarpEquivalenceTests.testABandOfTheMergeIsTheRowsOfTheWholeMerge
CloudAwareMergeTests.testTheExactRemapMakesTheSameMerge
MedianKernelEquivalenceTests.testExactKernelReturnsTheReferenceKernelsBytes
MedianKernelEquivalenceTests.testWideRowsWithEdgeHolesMatchTheReferenceKernel"
for t in $tests; do echo "Test Case '$t' passed (0.1 seconds)"; done > "$tmp/linux"
for t in $tests; do echo "Test Case '-[StarCppBridgeTests.${t%.*} ${t#*.}]' passed (0.1 seconds)."; done > "$tmp/macos"
skipped=MedianKernelEquivalenceTests.testWideRowsWithEdgeHolesMatchTheReferenceKernel
{ grep -v "$skipped" "$tmp/linux"
  echo "/x/MedianKernelEquivalenceTests.swift:161: $skipped : Test skipped: required true value - no exact-statistics kernel on this machine; nothing to compare"
  echo "Test Case '$skipped' skipped (0.0 seconds)"; } > "$tmp/skipped"
grep -v "$skipped" "$tmp/linux" > "$tmp/missing"
{ cat "$tmp/linux"
  echo "/x/New.swift:1: NewTests.testNew : Test skipped - no exact warp on this machine; nothing to compare"; } > "$tmp/unlisted"
check "all passed, Linux lines" 0 "$tmp/linux"
check "all passed, macOS lines" 0 "$tmp/macos"
check "a skipped kernel test is red" 1 "$tmp/skipped"
check "a kernel test that did not run is red" 1 "$tmp/missing"
check "an unlisted kernel test that skipped is red" 1 "$tmp/unlisted"
check "missing log is red" 1 "$tmp/absent"
exit "$fail"
