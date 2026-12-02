#!/bin/bash
# Exit check for s1508 (task #1508): Pause / Resume Processing in both clients, in StarCore, the macOS gui and the desktop.
set -e
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
python3 i18n/check.py | tail -1
(cd StarCore && swift test --filter 'StepRateVectorTests|ProcessingHeadline|FrameGraphBuilderPauseTests')
.mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
  -derivedDataPath .build/gui-dd -only-testing:starTests/ProcessingPauseTests -only-testing:starTests/BottomStatusTests test
JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}" \
  star-desktop/gradlew -p star-desktop test --tests '*ProcessingPauseTest' --tests '*StepRateVectorTest' --no-daemon
