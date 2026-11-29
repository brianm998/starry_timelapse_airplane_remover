#!/usr/bin/env bash
# Rewrites horizon_corpus/baseline.json from a fresh `corpus-eval --split all`, keeping its tolerances.
# Run it, and commit the result, after a change that improves the scores and after any change to
# horizon_test_bench/corpus/manifest.json: `mason run --needs compile --exclusive -- horizon_corpus/update_baseline.sh`.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/.."
python3 horizon_corpus/baseline.py preflight
out="$PWD/.build/horizon-corpus-baseline"
horizon_corpus/run_eval.sh "$out"
python3 horizon_corpus/baseline.py make "$out/results.json"
