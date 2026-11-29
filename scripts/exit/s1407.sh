#!/usr/bin/env bash
# s1407 exit check for task #1406: corpus-eval and its tests, and the StarCore horizon tests.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
swift test --disable-build-manifest-caching --package-path StarCore --filter Horizon
swift test --disable-build-manifest-caching --package-path horizon_test_bench
