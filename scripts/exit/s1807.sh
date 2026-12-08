#!/usr/bin/env bash
# s1807 exit check for task #2040: xcodebuild-signed.sh builds Debug StarDecisionTrees and skips missing media.
set -euo pipefail
if [ -n "${MASON_SKIP_SWIFT:-}" ]; then echo "s1807: skipped, MASON_SKIP_SWIFT is set"; exit 0; fi
if [ "$(uname)" != Darwin ]; then echo "s1807: skipped, not Darwin"; exit 0; fi
if ! command -v swift >/dev/null 2>&1; then echo "s1807: skipped, swift is missing"; exit 0; fi
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
bash -n .mason/scripts/xcodebuild-signed.sh
bash -n .mason/scripts/gui-tests.sh
cd pipeline
uv run pytest -q tests/test_xcodebuild_wrapper.py
uv run ruff check
echo "s1807 OK"
