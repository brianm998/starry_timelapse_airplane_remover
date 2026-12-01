#!/bin/bash
# Exit check for s1504 (task #1514): what a run deletes after rendering a video from a video.
set -e
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0
python3 i18n/check.py | tail -1
(cd StarCore && swift test --filter "RunCleanupTests|ConfigRoundTripTests")
(cd cli && swift test --filter "RunCleanupAfterRunTests|ExitCodeTests")
