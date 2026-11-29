#!/bin/bash
# Exit check for s1429 (task #1415): the horizon submission opt-in preference in both clients and the catalogue.
set -e
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0
python3 i18n/check.py | tail -1
.mason/scripts/gui-tests.sh -only-testing:starTests/HorizonSubmissionPreferenceTests -only-testing:starTests/IdRegistryTests
(cd star-desktop && JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}" ./gradlew test \
  --tests '*HorizonSubmission*' --tests '*IdRegistryTest' --no-daemon)
