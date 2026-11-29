#!/usr/bin/env bash
# s1406 exit check for task #1405: horizon_test_bench builds and all its tests (incl. ingest) pass.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
swift build --disable-build-manifest-caching --package-path horizon_test_bench
swift test --disable-build-manifest-caching --package-path horizon_test_bench
