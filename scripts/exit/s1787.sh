#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
cd pipeline && uv run pytest tests/test_xcodebuild_wrapper.py tests/test_mason_toml_nodes.py
