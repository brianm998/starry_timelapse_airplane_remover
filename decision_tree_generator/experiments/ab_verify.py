"""Two checks on a run made with -W (it then writes outlier_data.csv, one row of id + 35 values per blob).

1. Which classifier ran, and does the Swift evaluator agree with the Python one on real blobs?  The run's own
   scores (OutlierGroupPaintData.json) are compared with the all model evaluated in Python on the run's feature
   rows; the trash (dust.bin) is compared with the isolated model's score against the trash level (-0.5).

2. Do today's feature values match the star 0.7.0 values the models were fitted on?  Blobs of the run are paired
   with labelled 0.7.0 blobs covering nearly the same pixels (intersection over union >= --iou, default 0.8);
   for each pair the 35 values are compared, and the all model is evaluated on both rows.

    python3 ab_verify.py <window-dir> <star_temp-dir> <outlier_all.json> <outlier_isolated.json> [--iou 0.8]
"""
import json, os, sys
import numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "trainer"))
import starmodel
from ab_score import read_blobs, read_decisions

args = [a for a in sys.argv[1:]]
iou_min = 0.8
if "--iou" in args:
    i = args.index("--iou"); iou_min = float(args[i + 1]); del args[i:i + 2]
window_dir, temp_dir = args[0], args[1]
all_model, iso_model = json.load(open(args[2])), json.load(open(args[3]))
meta = json.load(open(f"{window_dir}/window.json"))
first, count, edge = meta["first_copied"], meta["count_copied"], 5


def read_rows(path):
    out = {}
    if not os.path.exists(path):
        return out
    for line in open(path):
        parts = line.strip().split(",")
        if len(parts) != 36:
            continue
        out[int(float(parts[0]))] = np.array([float(p) for p in parts[1:]])
    return out


member_run, member_py, member_iso = [], [], []
trash_iso = []
no_row = 0
pairs_new, pairs_old, pair_label = [], [], []
for rel in range(edge, count - edge):
    ldir, rdir = f"{window_dir}/labels/{first + rel}", f"{temp_dir}/outliers/{rel}"
    run, trash, rdec = read_blobs(f"{rdir}/outliers.bin"), read_blobs(f"{rdir}/dust.bin"), read_decisions(f"{rdir}/OutlierGroupPaintData.json")
    rows = read_rows(f"{rdir}/outlier_data.csv")
    if not rows:
        continue
    ids = [g for g in run if g in rows and g in rdec and rdec[g][1] is not None]
    no_row += sum(1 for g in run if g not in rows)
    if ids:
        x = np.array([rows[g] for g in ids])
        member_run += [rdec[g][1] for g in ids]
        member_py += list(starmodel.evaluate(all_model, x)["score"])
        member_iso += list(starmodel.evaluate(iso_model, x)["score"])
    tids = [g for g in trash if g in rows and g not in run]
    if tids:
        trash_iso += list(starmodel.evaluate(iso_model, np.array([rows[g] for g in tids]))["score"])
    # pair with 0.7.0 blobs by pixels
    lab, ldec, lrows = read_blobs(f"{ldir}/outliers.bin"), read_decisions(f"{ldir}/OutlierGroupPaintData.json"), read_rows(f"{ldir}/outlier_data.csv")
    if not lab:
        continue
    everything = list(lab.values()) + list(run.values()) + list(trash.values())
    w = 1 + max(int(a.max()) for a, _ in everything)
    h = 1 + max(int(b.max()) for _, b in everything)
    owner = np.full((h, w), -1, dtype=np.int32)
    for gid, (a, b) in lab.items():
        owner[b, a] = gid
    for source in (run, trash):
        for gid, (a, b) in source.items():
            if gid not in rows:
                continue
            o = owner[b, a]
            o = o[o >= 0]
            if len(o) == 0:
                continue
            vals, counts = np.unique(o, return_counts=True)
            best = int(vals[counts.argmax()]); inter = int(counts.max())
            union = len(a) + len(lab[best][0]) - inter
            if inter / union >= iou_min and best in lrows and best in ldec:
                pairs_new.append(rows[gid]); pairs_old.append(lrows[best]); pair_label.append(1 if ldec[best][0] else 0)

member_run, member_py, member_iso, trash_iso = map(np.array, (member_run, member_py, member_iso, trash_iso))
print("1. the run's scores against the Python evaluator")
print(f"   blobs kept or removed with a feature row: {len(member_run)} (no row: {no_row})")
if len(member_run):
    d = np.abs(member_run - member_py)
    print(f"   all model: |run score - python score| max {d.max():.3g}, median {np.median(d):.3g}, within 1e-6: {(d < 1e-6).mean():.4f}")
    print(f"   same decision (score > 0): {((member_run > 0) == (member_py > 0)).mean():.4f}")
    print(f"   isolated model on the same blobs: {(member_iso > -0.5).mean():.4f} are above the trash level (should be 1)")
if len(trash_iso):
    print(f"   trashed blobs: {len(trash_iso)}, isolated score at or under the trash level: {(trash_iso <= -0.5).mean():.4f} (should be 1)")

print(f"\n2. today's feature values against 0.7.0, blobs with pixel IoU >= {iou_min}")
print(f"   pairs: {len(pairs_new)} ({sum(pair_label)} labelled remove)")
if pairs_new:
    new, old, lab = np.array(pairs_new), np.array(pairs_old), np.array(pair_label)
    print("   feature                              same(1e-6)  median |rel diff|  90th pct")
    for j, name in enumerate(starmodel.FEATURES):
        a, b = new[:, j], old[:, j]
        both_nan = np.isnan(a) & np.isnan(b)
        rel = np.abs(a - b) / np.maximum(np.maximum(np.abs(a), np.abs(b)), 1e-12)
        rel = np.where(both_nan, 0, np.nan_to_num(rel, nan=1.0, posinf=1.0))
        print(f"   {name:<36} {(rel < 1e-6).mean():>9.3f} {np.median(rel):>17.3g} {np.percentile(rel, 90):>9.3g}")
    for label, model in (("all", all_model), ("isolated", iso_model)):
        pn, po = starmodel.evaluate(model, new), starmodel.evaluate(model, old)
        agree = ((pn["score"] > 0) == (po["score"] > 0)).mean()
        print(f"   {label} model on both rows: same decision {agree:.4f}; removes today {int((pn['score'] > 0).sum())}, on 0.7.0 values {int((po['score'] > 0).sum())}; "
              f"median |p diff| {np.median(np.abs(pn['probability'] - po['probability'])):.3g}")
        if label == "all":
            for name, s in (("today", pn["score"]), ("0.7.0", po["score"])):
                tp = int(((s > 0) & (lab == 1)).sum()); fp = int(((s > 0) & (lab == 0)).sum()); fn = int(((s <= 0) & (lab == 1)).sum())
                print(f"     on {name} values: right {tp}, wrong {fp}, missed {fn}")
