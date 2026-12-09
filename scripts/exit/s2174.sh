#!/usr/bin/env bash
# s2174 exit check for task #1663: the spike guard's unit tests (staircase beside an honest ledge
# repaired; cliffs, flat horizons, runs below and chainSteps=false untouched).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../StarCore"
swift test --disable-build-manifest-caching --filter HorizonSpikeGuardTests
