#!/usr/bin/env bash
# s1436 exit check for task #1430: horizon_test_bench has suites, builds, and its tests run green.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

grep -qF '[suite.build-horizon_test_bench]' .mason/mason.toml
grep -qF '[suite.test-horizon_test_bench]' .mason/mason.toml
grep -qF '"horizon_test_bench/**" = ["test-horizon_test_bench", "build-horizon_test_bench"]' .mason/mason.toml

.mason/scripts/link-artifacts.sh

log=$(mktemp)
trap 'rm -f "$log"' EXIT
swift build --disable-build-manifest-caching --package-path horizon_test_bench
swift test --disable-build-manifest-caching --package-path horizon_test_bench 2>&1 | tee "$log"
ran=$(sed -n 's/.*Executed \([0-9][0-9]*\) tests\{0,1\},.*/\1/p' "$log" | sort -n | tail -1)
if [ "${ran:-0}" -lt 47 ]; then
    echo "s1436: only ${ran:-0} tests executed, expected at least 47" >&2
    exit 1
fi
echo "s1436: OK, $ran tests executed"
