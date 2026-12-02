#!/bin/bash
# Exit check for s1544 (task #1544): artifact-needing suites link their own artifacts.
set -e
cd "$(dirname "$0")/../../pipeline"
uv run pytest tests/test_mason_toml_links_artifacts.py tests/test_mason_toml_decision_tree.py tests/test_mason_toml_nodes.py
