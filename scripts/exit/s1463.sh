#!/bin/bash
# Exit check for s1463 (task #1463): the gate workflows run every piped swift test with pipefail, and a pipeline
# test pins that. No build, no star run: the shells are shown on a fake command.
set -euo pipefail
cd "$(dirname "$0")/../.."

fail() { echo "FAIL: $*" >&2; exit 1; }

(cd pipeline && uv run pytest -q tests/test_pr_gate_workflow.py) || fail "tests/test_pr_gate_workflow.py"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf 'false 2>&1 | tee log\n' > "$tmp/step.sh"

# a step with `shell: bash`
! (cd "$tmp" && bash --noprofile --norc -eo pipefail step.sh) || fail "with pipefail the step should fail"
# a step with no shell
(cd "$tmp" && bash -e step.sh) || fail "without pipefail the step should pass, hiding the failure"

echo "s1463 OK"
