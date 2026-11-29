#!/bin/bash
# s1442 exit check for task #1450: every workflow installs apt packages through a retrying script.
# Reads the workflows as text and runs the retry script only against fake sudo and sleep, so nothing is installed.
set -euo pipefail
cd "$(dirname "$0")/../.."
cd pipeline
uv run pytest tests/test_apt_workflows.py tests/test_gherkin_workflow.py
echo "s1442 OK"
