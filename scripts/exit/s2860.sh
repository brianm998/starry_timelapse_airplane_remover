#!/bin/bash
# Exit check for s2860 (task #2855): pin 00082-17 is dropped.
set -e
cd "$(dirname "$0")/../.."
python3 -I - <<'PY'
import json
p = json.load(open("gherkin/removal-pins.json"))
ids = [x["id"] for x in p["pins"]]
assert "00082-17" not in ids
assert len(ids) == 37 and len(set(ids)) == 37
print("ok")
PY
