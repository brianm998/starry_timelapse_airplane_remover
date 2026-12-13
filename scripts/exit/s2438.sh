#!/usr/bin/env bash
# s2438 exit check for task #2468: generator tests pass and the committed notices are current. Builds nothing.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 -m unittest scripts/test_third_party_notices.py
python3 scripts/ci/check_pbxproj_ids.py
echo S2438-OK
