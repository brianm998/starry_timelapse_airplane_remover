"""Where are the labelled-remove blobs that a run never detected?

For each labelled-remove blob of the scored frames: its size, its centre height in the frame (0 top, 1 bottom)
and what the run did with it (removed / kept / trashed / no blob).  Prints the four outcomes by size band and by
height band, so "no blob" can be told apart as small fragments, ground below the horizon, or neither.

    python3 ab_missed.py <window-dir> <star_temp-dir> [frame-height]
"""
import json, os, sys
import numpy as np
from ab_score import read_blobs, read_decisions

window_dir, temp_dir = sys.argv[1], sys.argv[2]
meta = json.load(open(f"{window_dir}/window.json"))
first, count, edge = meta["first_copied"], meta["count_copied"], 5
rows = []   # (size, y fraction, outcome)
height = int(sys.argv[3]) if len(sys.argv) > 3 else None
for rel in range(edge, count - edge):
    ldir, rdir = f"{window_dir}/labels/{first + rel}", f"{temp_dir}/outliers/{rel}"
    lab, dec = read_blobs(f"{ldir}/outliers.bin"), read_decisions(f"{ldir}/OutlierGroupPaintData.json")
    run, trash, rdec = read_blobs(f"{rdir}/outliers.bin"), read_blobs(f"{rdir}/dust.bin"), read_decisions(f"{rdir}/OutlierGroupPaintData.json")
    if not lab:
        continue
    everything = list(lab.values()) + list(run.values()) + list(trash.values())
    w = 1 + max(int(x.max()) for x, _ in everything)
    h = 1 + max(int(y.max()) for _, y in everything)
    state = np.zeros((h, w), dtype=np.uint8)
    for x, y in trash.values():
        state[y, x] = np.maximum(state[y, x], 1)
    for gid, (x, y) in run.items():
        d = rdec.get(gid)
        state[y, x] = np.maximum(state[y, x], 3 if d is not None and d[0] else 2)
    for gid, (x, y) in lab.items():
        d = dec.get(gid)
        if d is None or not d[0]:
            continue
        s = int(state[y, x].max())
        rows.append((len(x), float(y.mean()) / (height or h), s))
if not rows:
    sys.exit("no labelled removes in the scored frames")
rows = np.array(rows)
names = {3: "removed", 2: "kept", 1: "trashed", 0: "no blob"}
print("labelled removes", len(rows), {names[k]: int((rows[:, 2] == k).sum()) for k in (3, 2, 1, 0)})
print("\nby size (pixels)      n   removed   kept  trashed  no blob")
for lo, hi in ((0, 20), (20, 50), (50, 100), (100, 300), (300, 1000), (1000, 10**9)):
    m = (rows[:, 0] >= lo) & (rows[:, 0] < hi)
    print(f"{lo:>6}-{hi if hi < 10**9 else 'up':<8} {int(m.sum()):>6}" + "".join(f" {int((rows[m, 2] == k).sum()):>8}" for k in (3, 2, 1, 0)))
print("\nby height (0 top)     n   removed   kept  trashed  no blob")
for i in range(10):
    m = (rows[:, 1] >= i / 10) & (rows[:, 1] < (i + 1) / 10)
    print(f"{i / 10:>6.1f}-{(i + 1) / 10:<8.1f} {int(m.sum()):>6}" + "".join(f" {int((rows[m, 2] == k).sum()):>8}" for k in (3, 2, 1, 0)))
