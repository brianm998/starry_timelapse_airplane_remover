#!/usr/bin/env bash
# s1423 exit check for task #1413: the horizon submission packager and the ingest of what it writes.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
FLAG=--disable-build-manifest-caching

swift test $FLAG --package-path StarCore --filter 'HorizonSubmission|FrameHorizonProcessor'
swift test $FLAG --package-path horizon_test_bench --filter IngestTests
echo "s1423 OK"
