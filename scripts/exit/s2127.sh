#!/usr/bin/env bash
# s2127 exit check for task #2107: both StarDecisionTrees caches have restore + guarded save steps.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import re
t = open(".github/workflows/mason-run.yml").read()
blocks = re.split(r"\n(?=      - name: )", t)
dt = [b for b in blocks if "StarDecisionTrees/lib/" in b and "uses: actions/cache" in b]
assert not [b for b in dt if "uses: actions/cache@" in b], "plain actions/cache still used"
saves = [b for b in dt if "uses: actions/cache/save@" in b]
restores = [b for b in dt if "uses: actions/cache/restore@" in b]
assert len(saves) == 2 and len(restores) == 2, (len(saves), len(restores))
for b in restores:
    assert re.search(r"\n        id: ", b)
for b in saves:
    assert "cache-hit != 'true'" in b
assert any("always()" in b and "lib/debug" in b for b in saves), "debug save lacks always()"
print("s2127 OK")
PY
