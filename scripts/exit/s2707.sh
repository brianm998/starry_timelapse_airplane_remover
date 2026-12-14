#!/bin/bash
# Exit check for s2707 (task #2741): the failing pins are dropped and the area text is marked models-only.
set -e
cd "$(dirname "$0")/../.."
python3 -I - <<'PY'
import json
p = json.load(open("gherkin/removal-pins.json"))
ids = [x["id"] for x in p["pins"]]
for gone in ("00082-3", "00083-2", "00092-3", "00090-1"):
    assert gone not in ids, gone
assert len(ids) == 38 and len(set(ids)) == 38
t = json.load(open("gherkin/removal-thresholds.json"))
assert "MODELS ONLY" in t["unchanged_outside_max_area"]["measured"]
print("ok")
PY
