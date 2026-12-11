#!/usr/bin/env bash
# s2329 exit check for task #2292: probeTarget unit tests pass. The Gherkin leg runs on GitHub CI only.
set -euo pipefail
cd "$(dirname "$0")/../../star-desktop"
./gradlew test --tests '*OutlierHitTest*'
