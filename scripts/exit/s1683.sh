#!/usr/bin/env bash
# s1683 exit check for task #1728: PlainArtTest passes; the next macos-15 ui run (read by hand) has no RENDER WEDGE.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../star-desktop"
./gradlew test --tests '*PlainArtTest*' compileGherkinTestKotlin
echo "Next: grep the Gherkin/desktop (macos-15) · ui log for 'RENDER WEDGE'; none expected."
