#!/usr/bin/env bash
# s1425 exit check for task #1408: the horizon corpus gate's suite, scripts, parser and impact entries.
# No star build, no GPU use, no corpus needed.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

uv run --project pipeline ruff check pipeline
uv run --project pipeline ruff check --config pipeline/pyproject.toml .mason/extensions horizon_corpus
uv run --project pipeline pyright --project pipeline/pyproject.toml
(cd pipeline && uv run pytest -q tests/test_mason_toml_horizon_corpus.py tests/test_horizon_corpus_parser.py \
  tests/test_impact.py)
echo "s1425 OK"
