"""Stored ground fits that star would use, as {frame: {neighbour: 3x3}} (HorizonConsensusOp.groundFits)."""
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1]); out = {}
for f, d in c.execute("select frame_index,data from homographies where type='earth'"):
    row = {str(w["frameIndex"]): w["homography"] for w in json.loads(d)["neighborHomography"]
           if w["alignmentState"] in (3, 4) and len(w.get("homography") or []) == 9}
    if row: out[str(f)] = row
json.dump(out, open(sys.argv[2], "w")); print(sys.argv[2], len(out), sum(map(len, out.values())))
