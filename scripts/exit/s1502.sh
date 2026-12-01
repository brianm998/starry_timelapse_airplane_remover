#!/usr/bin/env bash
# s1502 exit check for task #1520: the coverage script, its summariser and the report. It builds no part of star;
# the coverage run itself is scripts/ci/coverage.sh.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
bash -n scripts/ci/coverage.sh .mason/scripts/gui-tests.sh
(cd pipeline && uv run pytest -q tests/test_coverage_report.py)
for target in starcore cli daemon gui desktop; do
  grep -q "^| $target |" docs/test-coverage.md || { echo "s1502: the report does not name $target" >&2; exit 1; }
done
echo "s1502 OK"
