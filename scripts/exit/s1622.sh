#!/usr/bin/env bash
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd StarCore && swift test --filter HorizonSpikeGuardTests
