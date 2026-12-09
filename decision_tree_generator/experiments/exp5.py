"""Rerun of the parts of exp1 that depend on column names, with the names corrected (see exp4.py).

The isolated feature subset and the feature-importance list in exp1 took names from types.csv, which is
one column off for the last ten features. Here each column carries the name of what it really holds.
Run from the directory holding data.npz.
"""
import time
import numpy as np
import lightgbm as lgb
from sklearn.metrics import average_precision_score
import swift_forest as sf
import oldalgo as oa

SORT = sf.FEATURES
i = SORT.index("lineIntensityScore") + 1
F = SORT[:i] + ["linePixelScore"] + SORT[i:-1]      # what column j really holds
ISOLATED_OFF = {"numberOfNearbyOutliersInSameFrame", "nearbyDirectOverlapScore", "boundingBoxOverlapScore",
                "borderBrightness", "neighborLineThetaScore", "neighborLineRhoScore", "neighborLineSizeScore",
                "neighborLineBrightnessScore", "neighborLineDistanceScore"}
ALL = list(range(35))
ISO = [j for j in ALL if F[j] not in ISOLATED_OFF]

d = np.load("data.npz")
full = d["full"]
names = [n.replace("-aurora-topaz-star-v-0_7_0-strong-outliers", "").replace("LRT_", "") for n in d["names"]]
X = np.nan_to_num(full[:, :35], nan=0.0, posinf=1e30, neginf=-1e30)
y, seq = full[:, 35].astype(int), full[:, 38].astype(int)


def line(tag, score, yy):
    p = score >= 0
    tp, fp, fn = int((p & (yy == 1)).sum()), int((p & (yy == 0)).sum()), int((~p & (yy == 1)).sum())
    prec = tp / (tp + fp) if tp + fp else 0.0
    rec = tp / (tp + fn) if tp + fn else 0.0
    f1 = 2 * prec * rec / (prec + rec) if prec + rec else 0.0
    ap = average_precision_score(yy, score)
    print(f"  {tag:44s} prec {prec:.3f}  rec {rec:.3f}  F1 {f1:.3f}  AP {ap:.3f}", flush=True)
    return f1, ap


def gbm(Xtr, ytr, feats, n=400):
    m = lgb.LGBMClassifier(n_estimators=n, learning_rate=0.05, num_leaves=63, min_child_samples=40,
                           subsample=0.8, subsample_freq=1, colsample_bytree=0.8, verbose=-1, n_jobs=12)
    m.fit(Xtr[:, feats], ytr)
    return m


res = {}
for s in sorted(set(seq)):
    trm, tem = seq != s, seq == s
    Xtr, ytr, Xte, yte = X[trm], y[trm], X[tem], y[tem]
    print(f" held out: {names[s]}")
    out = {}
    m = gbm(Xtr, ytr, ISO)
    out["gbdt/isolated"] = line("GBDT 400x63 leaves [isolated]", m.predict_proba(Xte[:, ISO])[:, 1] - 0.5, yte)
    t0 = time.time()
    fo = oa.forest(Xtr, ytr, ISO)
    out["generator/isolated"] = line(f"generator algorithm 8 trees [isolated] {time.time()-t0:.0f}s", oa.forest_score(fo, Xte), yte)
    res[s] = out

print("== summary (mean over held-out sequences): F1 at default threshold, AP")
for k in ("gbdt/isolated", "generator/isolated"):
    print(f"  {k:20s} F1 {np.mean([res[s][k][0] for s in res]):.3f}  AP {np.mean([res[s][k][1] for s in res]):.3f}")

print("== feature importance (gain) of a GBDT trained on everything, corrected names")
m = gbm(X, y, ALL)
imp = m.booster_.feature_importance(importance_type="gain")
for j in np.argsort(-imp)[:35]:
    print(f"  {F[j]:36s} {100*imp[j]/imp.sum():5.1f}%")
