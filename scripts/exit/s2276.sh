#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
grep -q "^Summary: " docs/stages/s2276.md
[ -z "$(git ls-files pipeline)" ]
bash scripts/exit/s2256.sh
echo "s2276 OK"
