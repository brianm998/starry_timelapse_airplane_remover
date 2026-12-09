"""Pull per-frame labelled outlier feature rows off the share, keeping sequence + frame identity.

All frames: positive_data.csv (every positive row).
Every NEG_STRIDE-th frame: outlier_data.csv (id + features) + OutlierGroupPaintData.json (label + provenance).
"""
import os, sys, json, glob
import numpy as np
from concurrent.futures import ThreadPoolExecutor

ROOT = "/mnt/branch/star_validated"
NEG_STRIDE = 8
OUT = os.path.dirname(os.path.abspath(__file__))

def parse_csv(path):
    try:
        with open(path, "rb") as f:
            txt = f.read().decode("utf8", "replace")
    except OSError:
        return None
    rows = []
    for line in txt.split("\n"):
        if not line.strip():
            continue
        try:
            rows.append([float(x) for x in line.split(",")])
        except ValueError:
            pass
    return rows

def parse_paint(path):
    try:
        with open(path, "rb") as f:
            arr = json.load(f)
    except (OSError, ValueError):
        return None
    out = {}
    for i in range(0, len(arr) - 1, 2):
        gid, reason = arr[i], arr[i + 1]
        if "userSelected" in reason:
            out[gid] = (1 if reason["userSelected"]["_0"] else 0, 1)
        elif "fromClassifier" in reason:
            v = reason["fromClassifier"]["_0"]
            out[gid] = (1 if v > 0 else 0, 0)
    return out

def do_frame(args):
    seq_idx, seqdir, frame = args
    d = f"{seqdir}/{frame}"
    res = {"seq": seq_idx, "frame": frame, "pos": None, "full": None}
    pos = parse_csv(f"{d}/positive_data.csv")
    if pos is not None:
        res["pos"] = [r for r in pos if len(r) == 35]
    if frame % NEG_STRIDE == 0:
        rows = parse_csv(f"{d}/outlier_data.csv")
        paint = parse_paint(f"{d}/OutlierGroupPaintData.json")
        if rows is not None and paint is not None:
            full = []
            for r in rows:
                if len(r) != 36:
                    continue
                gid = int(r[0])
                lab, user = paint.get(gid, (0, -1))   # missing id => treated negative, as the Swift tool does
                full.append(r[1:] + [lab, user, gid])
            res["full"] = full
    return res

def main():
    seqs = sorted(glob.glob(f"{ROOT}/LRT_*-outliers"))
    names = [os.path.basename(s) for s in seqs]
    jobs = []
    for si, s in enumerate(seqs):
        frames = sorted(int(x) for x in os.listdir(s) if x.isdigit())
        jobs += [(si, s, fr) for fr in frames]
    print(len(jobs), "frame dirs", flush=True)
    pos_rows, full_rows = [], []
    done = 0
    with ThreadPoolExecutor(24) as ex:
        for res in ex.map(do_frame, jobs, chunksize=8):
            done += 1
            if done % 1000 == 0:
                print(done, len(pos_rows), len(full_rows), flush=True)
            if res["pos"]:
                for r in res["pos"]:
                    pos_rows.append(r + [res["seq"], res["frame"]])
            if res["full"]:
                for r in res["full"]:
                    full_rows.append(r + [res["seq"], res["frame"]])
    np.savez_compressed(f"{OUT}/data.npz",
                        pos=np.array(pos_rows, dtype=np.float64),
                        full=np.array(full_rows, dtype=np.float64),
                        names=np.array(names))
    print("DONE", len(pos_rows), len(full_rows), flush=True)

main()
