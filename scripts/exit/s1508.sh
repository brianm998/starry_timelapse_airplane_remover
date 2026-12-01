#!/usr/bin/env bash
# s1508 exit check for task #1508: Pause / Resume Processing in both clients.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
python3 i18n/check.py >/dev/null
pipeline/bin/starpipe heavy -- bash -c 'cd StarCore && swift test --disable-build-manifest-caching --filter "StepRateVectorTests|ProcessingHeadline|FrameGraphBuilderPauseTests"'
pipeline/bin/starpipe heavy -- .mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star \
  -configuration Debug -derivedDataPath .build/gui-dd -only-testing:starTests/ProcessingPauseTests \
  -only-testing:starTests/BottomStatusTests test
JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}" pipeline/bin/starpipe heavy -- \
  star-desktop/gradlew -p star-desktop test --tests '*ProcessingPauseTest' --tests '*StepRateVectorTest' --no-daemon
echo "s1508 OK"
