#!/bin/bash
# Exit check for s2391 (task #2304): the two gate data files parse, the dropped pin is gone and the new limit is recorded.
set -e
cd "$(dirname "$0")/../.."
python3 -I - <<'PY'
import json
t = json.load(open("gherkin/removal-thresholds.json"))
assert t["unchanged_outside_max_area"]["value"] == 66000
p = json.load(open("gherkin/removal-pins.json"))
assert "00090-1" not in [x["id"] for x in p["pins"]]
assert len(p["pins"]) == 41
print("ok")
PY
