#!/bin/bash
# Exit check for s1451 (task #1459): the xcodebuild wrapper tests pass repeatedly.
set -e
cd "$(dirname "$0")/../../pipeline"
for i in 1 2 3 4 5; do
  uv run pytest -q tests/test_xcodebuild_wrapper.py
done
uv run ruff check .
