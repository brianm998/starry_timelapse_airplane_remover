#!/usr/bin/env bash
# s1537 exit check for task #1540: user-upload names do not reach the corpus manifest.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../horizon_test_bench"
swift test --filter IngestTests
echo "s1537 OK"
