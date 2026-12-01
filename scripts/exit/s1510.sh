#!/usr/bin/env bash
# Exit check for s1510 (task #1521): the per-test coverage map generator, on made-up coverage. No star build.
set -euo pipefail
cd "$(dirname "$0")/../../pipeline"
STAR_USE_GPU_FOR_MERGE=0 uv run pytest -q tests/test_test_impact_map.py
