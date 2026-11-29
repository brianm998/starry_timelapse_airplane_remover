#!/usr/bin/env bash
# s1421 exit check for task #1428: decision_tree_generator builds and its tests pass against the pre-compiled
# StarDecisionTrees, and horizon_corpus/** selects no suites. Needs the linked artifacts
# (.mason/scripts/link-artifacts.sh). No GPU use.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
FLAG=--disable-build-manifest-caching

swift build $FLAG --package-path decision_tree_generator
swift test $FLAG --package-path decision_tree_generator
(cd pipeline && uv run pytest -q tests/test_impact.py)
echo "s1421 OK"
