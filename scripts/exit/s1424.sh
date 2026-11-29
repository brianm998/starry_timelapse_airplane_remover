#!/usr/bin/env bash
# s1424 exit check for task #1407: parser:horizon-corpus is lint and type clean, its tests pass and it passes
# MASON's plugin conformance kit. No star build, no GPU use.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

uv run --project pipeline ruff check pipeline
uv run --project pipeline ruff check --config pipeline/pyproject.toml .mason/extensions
uv run --project pipeline pyright --project pipeline/pyproject.toml
(cd pipeline && uv run pytest -q tests/test_horizon_corpus_parser.py)

# The checkout's own target/debug/conformance can predate protocol 3, so build the kit from its source.
kit="${MASON_CONFORMANCE:-}"
if [ -z "$kit" ]; then
  src="${MASON_SRC:-$HOME/git/mason}"
  target="$PWD/.build/mason-conformance"
  CARGO_TARGET_DIR="$target" cargo build --offline --locked --manifest-path "$src/Cargo.toml" --bin conformance
  kit="$target/debug/conformance"
fi
"$kit" plugin-kit .mason/extensions/horizon-corpus
echo "s1424 OK"
