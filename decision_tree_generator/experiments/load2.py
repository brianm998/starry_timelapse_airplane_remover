"""For whole sequences (every frame): read outliers.bin pixels, labels and the stored feature rows.

Per group we keep geometry derived from the pixels (centroid, principal axis, extent), the label, the provenance
and the 35 stored features, so cross-frame linking can be tested and joined to the tabular features.
usage: load2.py <sequence-substring> <out.npz> [max_frames]
"""
import os, sys, json, glob
import numpy as np
from concurrent.futures import ThreadPoolExecutor

ROOT = "/mnt/branch/star_validated"


def read_bin(path):
    try:
        a = np.fromfile(path, dtype="<u2")
    except OSError:
        return {}
    out = {}
    if len(a) == 0:
        return out
    n, i = int(a[0]), 1
    for _ in range(n):
        if i + 1 >= len(a):
            break
        gid, cnt = int(a[i]), int(a[i + 1])
        px = a[i + 2:i + 2 + cnt * 3].reshape(-1, 3)
        out[gid] = px
        i += 2 + cnt * 3
    return out


def geom(px):
    x, y, v = px[:, 0].astype(float), px[:, 1].astype(float), px[:, 2].astype(float)
    cx, cy = x.mean(), y.mean()
    if len(x) < 2:
        return [cx, cy, 0.0, 1.0, 1.0, len(x), v.mean(), v.max()]
    dx, dy = x - cx, y - cy
    sxx, syy, sxy = (dx * dx).mean(), (dy * dy).mean(), (dx * dy).mean()
    theta = 0.5 * np.arctan2(2 * sxy, sxx - syy)          # major axis direction
    ux, uy = np.cos(theta), np.sin(theta)
    along = dx * ux + dy * uy
    across = -dx * uy + dy * ux
    return [cx, cy, theta, along.max() - along.min() + 1, across.max() - across.min() + 1, len(x), v.mean(), v.max()]


def parse_paint(path):
    try:
        arr = json.load(open(path, "rb"))
    except (OSError, ValueError):
        return {}
    out = {}
    for i in range(0, len(arr) - 1, 2):
        gid, reason = arr[i], arr[i + 1]
        if "userSelected" in reason:
            out[gid] = (1 if reason["userSelected"]["_0"] else 0, 1)
        elif "fromClassifier" in reason:
            out[gid] = (1 if reason["fromClassifier"]["_0"] > 0 else 0, 0)
    return out


def parse_csv(path):
    out = {}
    try:
        txt = open(path, "rb").read().decode("utf8", "replace")
    except OSError:
        return out
    for line in txt.split("\n"):
        p = line.split(",")
        if len(p) == 36:
            try:
                r = [float(q) for q in p]
            except ValueError:
                continue
            out[int(r[0])] = r[1:]
    return out


def do_frame(args):
    seqdir, frame = args
    d = f"{seqdir}/{frame}"
    blobs = read_bin(f"{d}/outliers.bin")
    paint = parse_paint(f"{d}/OutlierGroupPaintData.json")
    feats = parse_csv(f"{d}/outlier_data.csv")
    rows = []
    for gid, px in blobs.items():
        if len(px) == 0:
            continue
        lab, user = paint.get(gid, (0, -1))
        f = feats.get(gid)
        rows.append([frame, gid, lab, user, 1.0 if f else 0.0] + geom(px) + (f if f else [0.0] * 35))
    return rows


def main():
    sub, out = sys.argv[1], sys.argv[2]
    maxf = int(sys.argv[3]) if len(sys.argv) > 3 else 10 ** 9
    seqdir = [s for s in sorted(glob.glob(f"{ROOT}/LRT_*-outliers")) if sub in s][0]
    frames = sorted(int(x) for x in os.listdir(seqdir) if x.isdigit())[:maxf]
    print(seqdir, len(frames), flush=True)
    rows, done = [], 0
    with ThreadPoolExecutor(24) as ex:
        for r in ex.map(do_frame, [(seqdir, f) for f in frames], chunksize=4):
            rows += r
            done += 1
            if done % 200 == 0:
                print(done, len(rows), flush=True)
    np.savez_compressed(out, rows=np.array(rows, dtype=np.float64))
    print("DONE", len(rows), flush=True)


main()
