#!/usr/bin/env bash
# s3780 exit check for task #3636: the compiler warning gate's own tests pass, and each workflow still runs the gate.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 -B scripts/ci/test_check_warnings.py
for f in pr-gate cli gherkin; do
  grep -q 'scripts/ci/check_warnings.py --must-compile\|scripts/ci/check_warnings.py$' ".github/workflows/$f.yml" ||
    { echo "FAIL: $f.yml does not run the warning check"; exit 1; }
done
echo "s3780 OK"
