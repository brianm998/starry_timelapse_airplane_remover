#!/usr/bin/env bash
# s2450 exit check for task #2445: closing a session removes its scratch folder (keeping output that lives
# inside it), and the startup sweep removes only abandoned UUID session folders.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../daemon"
swift test --filter 'SessionCloseTests.testClosing(RemovesTheScratchFolder|KeepsOutputThatLivesInScratch)|SessionManagerTests.testTheStartupSweepRemovesOnlyAbandonedSessionFolders'
