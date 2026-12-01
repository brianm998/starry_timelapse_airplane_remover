#!/bin/bash
# Exit check for s1474 (task #1467): the pr-gate Linux job has no separate video test step. No build, no network
# beyond what uv needs for the pipeline's tests.
set -euo pipefail
cd "$(dirname "$0")/../.."

if grep -nE 'StarCore video tests|starcore-video-test' .github/workflows/pr-gate.yml; then
  echo "FAIL: pr-gate.yml still has the separate video test step or its log" >&2; exit 1
fi
bash scripts/exit/s1445.sh
bash scripts/exit/s1448.sh
(cd pipeline && uv run pytest -q tests/test_pr_gate_workflow.py)
echo "s1474 OK"
