#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
grep -q "^Summary: " docs/stages/s2256.md
# pipeline/monitor stays until develop drops its build-/test-monitor suites (follow-up task)
[ -z "$(git ls-files pipeline | grep -v '^pipeline/monitor/')" ]
if git grep -q star''pipe -- ':!docs/stages' ':!docs/decisions' ':!scripts/exit/s2256.sh' ':!pipeline/monitor'; then exit 1; fi
echo "s2256 OK"
