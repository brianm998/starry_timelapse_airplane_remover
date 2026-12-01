#!/usr/bin/env bash
# s1499 exit check for task #1507: pause and resume a processing run (StarCore, stard and the Kotlin client's methods).
# CPU merge only.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
cmp <(grep -v 'option java_' daemon/proto/star.proto) <(grep -v 'option java_' star-desktop/proto/star.proto)
(cd StarCore && swift test --disable-build-manifest-caching --filter FrameGraphBuilderPauseTests)
(cd daemon && swift test --disable-build-manifest-caching --filter 'ProcessingPauseTests|DispatcherTests')
star-desktop/gradlew -p star-desktop checkProtoSync compileKotlin
echo "s1499 OK"
