#!/usr/bin/env bash
# s2646 exit check for task #2470: the floor check and the desktop hang-retry script tests pass; no retry wrapper left.
set -euo pipefail
cd "$(dirname "$0")/../.."
bash scripts/ci/test_prove_tests_ran.sh
python3 -I - <<'PY'
import sys, tempfile, pathlib
sys.path.insert(0, "gherkin/tests")
import test_desktop_retry as t
for n in dir(t):
    if n.startswith("test_"):
        with tempfile.TemporaryDirectory() as d:
            getattr(t, n)(pathlib.Path(d))
PY
! grep -n 'nick-fields/retry' .github/workflows/pr-gate.yml
! grep -B8 'run-desktop-features.sh' .github/workflows/gherkin.yml | grep -q 'nick-fields/retry'
