#!/usr/bin/env bash
# s3875: pr-gate skips its macOS jobs on a landing branch only, and a skipped job proves nothing.
set -euo pipefail
cd "$(dirname "$0")/../../.github/scripts"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest test_pr_gate_landing test_already_proven
