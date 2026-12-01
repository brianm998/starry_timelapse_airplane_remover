#!/usr/bin/env bash
# s1501 exit check for task #1517: the horizon interaction record, from both painters to the corpus loader.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
FLAG=--disable-build-manifest-caching

swift test $FLAG --package-path StarCore --filter 'HorizonSubmission|FrameHorizonProcessor'
swift test $FLAG --package-path daemon --filter HorizonSubmissionRPCTests
swift test $FLAG --package-path horizon_test_bench --filter 'IngestTests|CorpusTests'
(cd horizon_test_bench/relay && node --test test/*.test.js)
python3 -m unittest discover horizon_corpus/tests
.mason/scripts/gui-tests.sh -only-testing:starTests/HorizonPaintStateTests
JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}" \
  star-desktop/gradlew -p star-desktop checkProtoSync test --tests '*HorizonPaintStateTest'
echo "s1501 OK"
