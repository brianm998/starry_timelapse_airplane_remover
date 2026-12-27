#!/usr/bin/env bash
# Exit check for s4214 (task #4053): shards.py's tests, and pr-gate's three test steps going through it. No star build.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 -B .mason/scripts/test_shards.py
y=.github/workflows/pr-gate.yml
[ "$(grep -c 'python3 .mason/scripts/shards.py' $y)" -eq 3 ]
[ "$(grep -c -- '--serial-shard MemoryMonitorTests$' $y)" -eq 2 ]
[ "$(grep -c -- '--serial-shard BackgroundExtractionSessionTests$' $y)" -eq 1 ]
[ "$(grep -c -- '--serial-shard HorizonSubmissionUploaderTests ' $y)" -eq 2 ]
! grep -E '^[^#]*swift test .*--package-path (StarCore|daemon)' $y
