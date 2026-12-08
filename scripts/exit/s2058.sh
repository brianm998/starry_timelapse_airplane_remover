#!/usr/bin/env bash
# s2058 exit check for task #2041: the horizon corpus parser judges inline records, no node file needed.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../../pipeline"
uv run pytest tests/test_horizon_corpus_parser.py tests/test_mason_toml_horizon_corpus.py tests/test_mason_toml_nodes.py
