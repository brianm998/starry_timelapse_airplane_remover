#!/usr/bin/env bash
# s1458 exit check for task #1409: the nightly horizon corpus run, its unit tests and its suite entry.
# The mason CLI and the eval are stubbed: no star build, no GPU use, no corpus needed.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0 PYTHONDONTWRITEBYTECODE=1
cd "$(dirname "$0")/../.."

python3 -m unittest discover horizon_corpus/tests
uv run --project pipeline ruff check pipeline
uv run --project pipeline ruff check --config pipeline/pyproject.toml horizon_corpus
(cd pipeline && uv run pytest -q tests/test_mason_toml_horizon_corpus.py tests/test_impact.py)
echo "s1458 OK"
