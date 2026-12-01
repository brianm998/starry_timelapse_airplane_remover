#!/usr/bin/env bash
# s1455 exit check for task #1412: the drain's tests, and horizon_test_bench (incl. ingest review --only).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
python3 -m unittest discover -s horizon_corpus/tests -v
bash .mason/scripts/seed-swiftpm.sh horizon_test_bench
swift test --disable-build-manifest-caching --skip-update --package-path horizon_test_bench
