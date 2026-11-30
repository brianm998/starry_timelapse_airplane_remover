#!/bin/bash
# Exit check for s1454 (task #1414): the horizon submission uploader, its daemon RPCs, the relay and the protos.
set -e
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0
(cd horizon_test_bench/relay && node --test test/*.test.js)
(cd StarCore && swift test --disable-build-manifest-caching --filter "HorizonSubmission")
(cd daemon && swift test --disable-build-manifest-caching --filter "HorizonSubmissionRPCTests|DispatcherTests")
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
star-desktop/gradlew -p star-desktop checkProtoSync compileKotlin
echo "s1454 OK"
