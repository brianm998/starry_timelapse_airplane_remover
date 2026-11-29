#!/usr/bin/env bash
# s1391 exit check for task #1404: horizon_test_bench builds and its corpus/split tests pass.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
test "$(python3 -c 'import json;m=json.load(open("horizon_test_bench/corpus/manifest.json"));print(m["schema"],len(m["samples"]))')" = "1 0"
swift build --disable-build-manifest-caching --package-path horizon_test_bench
swift test --disable-build-manifest-caching --package-path horizon_test_bench
