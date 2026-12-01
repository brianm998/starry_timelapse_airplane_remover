#!/usr/bin/env bash
# s1506 exit check for task #1504: the processing dialog's settings gear, in both clients.
# Runs both clients' tests of it. No GPU merge, nothing on screen.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
star-desktop/gradlew -p star-desktop test --tests '*ProcessingModalSettingsGearTest' --rerun
.mason/scripts/gui-tests.sh -only-testing:starTests/ProcessingModalSettingsGearTests
echo "s1506 OK"
