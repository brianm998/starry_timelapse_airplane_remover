#!/usr/bin/env bash
# s1595 exit check for task #1606: the modal's newest-frame loader prefers the thumbnail size.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../star-desktop"
./grad[l]ew test --tests '*ProcessingNewestLoader*' compileKotlin compileGherkinTestKotlin
