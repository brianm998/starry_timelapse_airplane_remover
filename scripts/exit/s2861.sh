#!/bin/bash
# Exit check for s2861 (task #2856): pin 00082-17 is dropped, earlier drops stay dropped.
set -e
cd "$(dirname "$0")/../.."
python3 -I - <<'PY'
import json
p = json.load(open("gherkin/removal-pins.json"))
ids = [x["id"] for x in p["pins"]]
for gone in ("00082-17", "00082-3", "00083-2", "00092-3", "00090-1"):
    assert gone not in ids, gone
assert len(ids) == 37 and len(set(ids)) == 37
print("ok")
PY
