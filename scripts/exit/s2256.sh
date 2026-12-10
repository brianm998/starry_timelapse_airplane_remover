#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
grep -q "^Summary: " docs/stages/s2256.md
[ -z "$(git ls-files pipeline)" ]
! git grep -n starpipe -- ':!docs/stages' ':!docs/decisions' ':!scripts/exit/s2256.sh'
echo "s2256 OK"
