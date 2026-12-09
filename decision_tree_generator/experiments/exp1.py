"""Tabular experiments on the per-frame labelled data (sequence + frame identity kept).

E1 label provenance, E2 shipped forests, E3 leakage (random split vs held-out sequence),
E4 generator algorithm vs CART / random forest / gradient boosting on identical held-out-sequence folds.
"""
import time, sys
import numpy as np
import lightgbm as lgb
from sklearn.tree import DecisionTreeClassifier
from sklearn.ensemble import RandomForestClassifier
from sklearn.metrics import average_precision_score
import swift_forest as sf
import oldalgo as oa

F = sf.FEATURES
ISOLATED_OFF = {"numberOfNearbyOutliersInSameFrame", "nearbyDirectOverlapScore", "boundingBoxOverlapScore",
                "borderBrightness", "neighborLineThetaScore", "neighborLineRhoScore", "neighborLineSizeScore",
                "neighborLineBrightnessScore", "neighborLineDistanceScore"}
ALL = list(range(35))
ISO = [i for i in ALL if F[i] not in ISOLATED_OFF]
POSITION = {"centerX", "centerY", "minX", "minY", "maxX", "maxY"}
NOPOS = [i for i in ALL if F[i] not in POSITION]

d = np.load("data.npz")
full, names = d["full"], [n.replace("-aurora-topaz-star-v-0_7_0-strong-outliers", "").replace("LRT_", "") for n in d["names"]]
X, y, user, seq, frame = full[:, :35], full[:, 35].astype(int), full[:, 36].astype(int), full[:, 38].astype(int), full[:, 39].astype(int)
X = np.nan_to_num(X, nan=0.0, posinf=1e30, neginf=-1e30)
seqs = sorted(set(seq))


def prf(score, yy, thr=0.0):
    p = score >= thr
    tp, fp, fn = int((p & (yy == 1)).sum()), int((p & (yy == 0)).sum()), int((~p & (yy == 1)).sum())
    prec = tp / (tp + fp) if tp + fp else 0.0
    rec = tp / (tp + fn) if tp + fn else 0.0
    f1 = 2 * prec * rec / (prec + rec) if prec + rec else 0.0
    acc = float((p == (yy == 1)).mean())
    return prec, rec, f1, acc


def line(tag, score, yy, thr=0.0):
    prec, rec, f1, acc = prf(score, yy, thr)
    ap = average_precision_score(yy, score) if 0 < yy.sum() < len(yy) else float("nan")
    print(f"  {tag:44s} acc {acc:.4f}  prec {prec:.3f}  rec {rec:.3f}  F1 {f1:.3f}  AP {ap:.3f}", flush=True)
    return f1, ap


print("== E1 rows / labels / provenance per sequence (every 8th frame)")
for s in seqs:
    m = seq == s
    print(f"  {names[s]:28s} rows {m.sum():8d}  pos {y[m].sum():6d} ({100*y[m].mean():.2f}%)  frames {len(set(frame[m])):4d}"
          f"  userSelected {int((user[m]==1).sum())}  fromClassifier {int((user[m]==0).sum())}  noEntry {int((user[m]==-1).sum())}")
print(f"  always-'keep' accuracy overall: {1-y.mean():.4f}")

print("== E2 shipped forests on this data (they were trained on a random 90% sample that overlaps it)")
for name, tag in (("2436760d", "shipped .all forest"), ("f9f52500", "shipped .isolated forest")):
    forest = sf.load_forest(name)
    sc = sf.forest_score(forest, X)
    line(tag + " (all seqs)", sc, y)
    for s in seqs:
        line(f"    {names[s]}", sc[seq == s], y[seq == s])


def gbm(Xtr, ytr, feats, n=400):
    m = lgb.LGBMClassifier(n_estimators=n, learning_rate=0.05, num_leaves=63, min_child_samples=40,
                           subsample=0.8, subsample_freq=1, colsample_bytree=0.8, verbose=-1, n_jobs=12)
    m.fit(Xtr[:, feats], ytr)
    return m


print("== E3 leakage: the same model scored on a random 10% of rows vs on a sequence it never saw")
rng = np.random.default_rng(0)
perm = rng.permutation(len(y))
te, tr = perm[: len(y) // 10], perm[len(y) // 10:]
m = gbm(X[tr], y[tr], ALL)
line("GBDT, random 90/10 row split", m.predict_proba(X[te][:, ALL])[:, 1] - 0.5, y[te])
t0 = time.time()
tree = oa.forest(X[tr], y[tr], ALL)
line("generator algorithm, random 90/10 row split", oa.forest_score(tree, X[te]), y[te])
print(f"    (generator algorithm, 8 trees: {time.time()-t0:.0f}s, leaves/depth of tree 0: {oa.shape(tree[0][0])})")

print("== E4 held-out sequence (train on the other sequences, test on the one named)")
res = {}
for s in seqs:
    trm, tem = seq != s, seq == s
    if y[tem].sum() < 20:
        continue
    Xtr, ytr, Xte, yte = X[trm], y[trm], X[tem], y[tem]
    print(f" held out: {names[s]}  (train {trm.sum()} rows / {ytr.sum()} pos, test {tem.sum()} rows / {yte.sum()} pos)")
    out = {}
    for tag, feats in (("all", ALL), ("isolated", ISO)):
        t0 = time.time(); fo = oa.forest(Xtr, ytr, feats); t_old = time.time() - t0
        out[f"generator/{tag}"] = line(f"generator algorithm 8 trees [{tag}] {t_old:.0f}s", oa.forest_score(fo, Xte), yte)
        t0 = time.time(); m = gbm(Xtr, ytr, feats); t_g = time.time() - t0
        out[f"gbdt/{tag}"] = line(f"GBDT 400x63 leaves [{tag}] {t_g:.0f}s", m.predict_proba(Xte[:, feats])[:, 1] - 0.5, yte)
    t0 = time.time()
    c = DecisionTreeClassifier(min_samples_leaf=20, class_weight=None, random_state=0).fit(Xtr, ytr)
    out["cart"] = line(f"CART gini, min leaf 20 ({c.get_n_leaves()} leaves) {time.time()-t0:.0f}s", c.predict_proba(Xte)[:, 1] - 0.5, yte)
    t0 = time.time()
    r = RandomForestClassifier(n_estimators=100, min_samples_leaf=5, n_jobs=12, random_state=0).fit(Xtr, ytr)
    out["rf"] = line(f"random forest 100 trees {time.time()-t0:.0f}s", r.predict_proba(Xte)[:, 1] - 0.5, yte)
    m = gbm(Xtr, ytr, NOPOS)
    out["gbdt/nopos"] = line("GBDT [all minus x/y position]", m.predict_proba(Xte[:, NOPOS])[:, 1] - 0.5, yte)
    res[s] = out

print("== E4 summary (mean over held-out sequences): F1 at default threshold, AP")
keys = list(next(iter(res.values())).keys())
for k in keys:
    print(f"  {k:20s} F1 {np.mean([res[s][k][0] for s in res]):.3f}  AP {np.mean([res[s][k][1] for s in res]):.3f}")

print("== feature importance (gain) of a GBDT trained on everything")
m = gbm(X, y, ALL)
imp = m.booster_.feature_importance(importance_type="gain")
for i in np.argsort(-imp)[:35]:
    print(f"  {F[i]:36s} {100*imp[i]/imp.sum():5.1f}%")
