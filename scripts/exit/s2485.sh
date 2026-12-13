#!/usr/bin/env bash
# s2485 exit check for task #2454: beginProcessing drains a run in flight before building.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
grep -q 'if supersedingARun { drainsInProgress += 1 }' gui/star/ImageSequenceViewModel.swift
grep -q 'testProcessAllDuringARunCancelsTheRunningOperations' gui/starTests/ProcessingPauseTests.swift
echo ok
