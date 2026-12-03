#!/usr/bin/env bash
# s1590 exit check for task #1605: the Reduce Motion gear test passes.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../star-desktop"
./gradlew test --tests '*ProcessingArtTest*' compileGherkinTestKotlin
