#!/usr/bin/env bash
# s1592 exit check for task #1607: PlainArtTest passes; the next Windows ui run (read by hand) has no RENDER WEDGE / processing.modal timeout.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../star-desktop"
./gradlew test --tests '*PlainArtTest*' compileGherkinTestKotlin
echo "Next: grep the Gherkin/desktop (windows-2022) · ui log for 'RENDER WEDGE' and 'processing.modal'; none expected."
