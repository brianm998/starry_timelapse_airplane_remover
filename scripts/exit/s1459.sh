#!/bin/bash
# Exit check for s1459 (task #1416): the horizon submission prompt in both clients, the automatic-horizon read and RPC, and the
# catalogue.  Heavy steps: run it under `mason run --exclusive`.
set -eo pipefail
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
python3 i18n/check.py | tail -1
swift test --disable-build-manifest-caching --package-path StarCore --filter 'HorizonSubmission(Uploader)?Tests'
swift test --disable-build-manifest-caching --package-path daemon --filter 'HorizonSubmissionRPCTests|DispatcherTests'
.mason/scripts/gui-tests.sh -only-testing:starTests/HorizonSubmissionPromptTests \
  -only-testing:starTests/HorizonSubmissionPreferenceTests -only-testing:starTests/IdRegistryTests \
  -only-testing:starTests/NoHardCodedStringsTests -only-testing:starTests/HorizonPaintStateTests
(cd star-desktop && ./gradlew checkProtoSync test --tests '*HorizonSubmission*' --tests '*IdRegistryTest' --tests '*Horizon*' --no-daemon)
echo "s1459 OK"
