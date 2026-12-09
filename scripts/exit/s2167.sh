#!/usr/bin/env bash
# s2167 exit check for task #2134: the nightly's eval and file modes (unit tests, stubbed mason and eval; no build).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
python3 -m unittest discover horizon_corpus/tests
echo "s2167 OK"
