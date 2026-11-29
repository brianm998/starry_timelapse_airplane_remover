#!/usr/bin/env bash
# s1437 exit check for task #1431: the whole horizon_test_bench test run is green.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

swift test --disable-build-manifest-caching --package-path horizon_test_bench
echo "s1437 OK"
