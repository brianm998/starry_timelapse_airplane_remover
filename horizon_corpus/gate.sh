#!/usr/bin/env bash
# MASON suite test-horizon-corpus: evaluate the corpus and name the results (path line, then the two inline JSON
# records, so a node's files are not needed) for parser:horizon-corpus, which
# judges them against baseline.json. Fails, never skips, on a missing corpus, an empty manifest or a stale
# baseline. Run it as `mason run --needs compile --exclusive -- horizon_corpus/gate.sh`.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/.."
python3 horizon_corpus/baseline.py check
out="$PWD/.build/horizon-corpus"
horizon_corpus/run_eval.sh "$out"
echo "HORIZON-CORPUS-RESULTS $out/results.json"
python3 horizon_corpus/baseline.py inline "$out/results.json"
