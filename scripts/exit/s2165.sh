#!/usr/bin/env bash
# s2165 exit check for task #1662: selfScore has no mid-frame preference.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
! grep -q 'abs(heightFrac - 0.5)' StarCore/Sources/StarCore/CombinedHorizonDetector.swift
echo "s2165 OK"
