#!/bin/bash
# s1432 exit check for task #1447: the Gherkin Linux legs install apt packages through the retrying script.
# Runs the script only against fake sudo and sleep, so nothing is installed.
set -euo pipefail
cd "$(dirname "$0")/../.."
bash -n scripts/ci/apt-install-retry.sh
cd pipeline
uv run pytest tests/test_gherkin_workflow.py
echo "s1432 OK"
