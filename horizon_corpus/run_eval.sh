#!/usr/bin/env bash
# Builds horizon_test_bench in release and runs `corpus-eval` into the directory given, on the split given
# (default `all`). Shared by gate.sh, update_baseline.sh (both all) and nightly.py (dev).
# CPU merge only: this Mac cannot run the GPU one.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
out="${1:?usage: run_eval.sh <output directory> [split]}"
split="${2:-all}"
cd "$(dirname "$0")/.."
build=(swift build -c release --disable-build-manifest-caching --package-path horizon_test_bench)
"${build[@]}"
bin="$("${build[@]}" --show-bin-path)"
rm -rf "$out"
"$bin/horizon_test_bench" corpus-eval --split "$split" --out "$out"
