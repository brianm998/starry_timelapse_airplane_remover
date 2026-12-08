#!/usr/bin/env bash
# s1730 exit check for task #1969: the Hough connector brightness-image tests pass (CPU merge only).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../StarCore"
swift test --disable-build-manifest-caching --filter HoughMatrix
echo "s1730 OK (A2 pins not covered by this script)"
