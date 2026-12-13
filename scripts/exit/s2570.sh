#!/usr/bin/env bash
# s2570 exit check for task #2615: the write retry helper behaves.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../StarCore"
swift test --filter ConfigWriteRetryTests
