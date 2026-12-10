#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
grep -q "^Summary: " docs/stages/s2256.md
[ -z "$(git ls-files pipeline)" ]
if git grep -q star''pipe -- ':!docs/stages' ':!docs/decisions' ':!scripts/exit/s2256.sh'; then exit 1; fi
echo "s2256 OK"
