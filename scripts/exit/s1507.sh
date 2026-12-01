#!/bin/bash
# Exit check for s1507 (task #1506): the processing dialog's flipbook of finished frames.
set -e
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0
.mason/scripts/link-artifacts.sh
python3 i18n/check.py | tail -1
.mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
  -derivedDataPath .build/gui-dd \
  -only-testing:starTests/LongestCompleteRunTests \
  -only-testing:starTests/ProcessingFlipbookTests \
  -only-testing:starTests/NewestCompleteFrameTests \
  -only-testing:starTests/ProcessingThumbnailSwapTests \
  -only-testing:starTests/ProcessingThumbnailPositionTests \
  test
(cd star-desktop && ./gradlew test --tests 'com.star.desktop.domain.ProcessingStatusTest' \
  --tests 'com.star.desktop.ui.dialogs.ProcessingThumbnailTest')
