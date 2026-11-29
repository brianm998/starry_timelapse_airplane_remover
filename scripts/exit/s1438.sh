#!/usr/bin/env bash
# s1438 exit check for task #1432: the horizon test bench's corpus tests.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
FLAG=--disable-build-manifest-caching

swift test $FLAG --package-path horizon_test_bench --filter CorpusTests
echo "s1438 OK"
