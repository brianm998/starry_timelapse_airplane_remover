"""The 07_06_2025 'big' hand-validated set (local CSVs, no sequence identity; split is the repo's every-10th-row split).
Shipped forests vs a GBDT trained on big-train. Note the split leaks (same objects on both sides)."""
import time, numpy as np, polars as pl, lightgbm as lgb
from sklearn.metrics import average_precision_score, precision_recall_curve
import swift_forest as sf
B = "/qp/star_validated/07_06_2025-big"
cols = [f"c{i}" for i in range(35)]
def rd(path, every=1):
    t = time.time()
    lf = pl.scan_csv(path, has_header=False, new_columns=cols, schema_overrides={c: pl.Float64 for c in cols}, ignore_errors=True)
    if every > 1:
        lf = lf.with_row_index("i").filter(pl.col("i") % every == 0).drop("i")
    a = lf.collect(engine="streaming").to_numpy()
    print(f"read {path} every {every}: {a.shape} in {time.time()-t:.0f}s", flush=True)
    return np.nan_to_num(a, nan=0.0, posinf=1e30, neginf=-1e30)
Xte = np.vstack([rd(f"{B}-test/positive_data.csv"), rd(f"{B}-test/negative_data.csv")])
npos = sum(1 for _ in open(f"{B}-test/positive_data.csv"))
yte = np.zeros(len(Xte), dtype=int); yte[:npos] = 1
print("test rows", len(yte), "pos", yte.sum(), "always-keep accuracy", 1 - yte.mean())
def report(tag, sc, thr):
    p = sc >= thr
    tp, fp, fn = (p & (yte == 1)).sum(), (p & (yte == 0)).sum(), (~p & (yte == 1)).sum()
    print(f"  {tag:34s} acc {(p == (yte == 1)).mean():.5f} prec {tp/max(tp+fp,1):.3f} rec {tp/(tp+fn):.3f} "
          f"TP {tp} FP {fp} FN {fn}  AP {average_precision_score(yte, sc):.3f}", flush=True)
for name, tag in (("2436760d", "shipped .all forest"), ("f9f52500", "shipped .isolated forest")):
    t = time.time(); sc = sf.forest_score(sf.load_forest(name), Xte)
    report(tag, sc, 0.0)
EVERY = 5
Xn = rd(f"{B}-train/negative_data.csv", EVERY); Xp = rd(f"{B}-train/positive_data.csv")
Xtr = np.vstack([Xp, Xn]).astype(np.float32); ytr = np.zeros(len(Xtr), dtype=int); ytr[:len(Xp)] = 1
w = np.ones(len(Xtr)); w[len(Xp):] = EVERY          # undo the negative subsampling
del Xn, Xp
t = time.time()
m = lgb.LGBMClassifier(n_estimators=600, learning_rate=0.05, num_leaves=127, min_child_samples=40, subsample=0.8,
                       subsample_freq=1, colsample_bytree=0.8, verbose=-1, n_jobs=12).fit(Xtr, ytr, sample_weight=w)
print(f"GBDT trained on {len(Xtr)} rows in {time.time()-t:.0f}s")
sc = m.predict_proba(Xte.astype(np.float32))[:, 1]
report("GBDT all features @0.5", sc, 0.5)
pr, rc, th = precision_recall_curve(yte, sc)
for target in (0.9, 0.95, 0.99):
    k = np.where(pr[:-1] >= target)[0]
    if len(k): print(f"   GBDT at precision {target}: recall {rc[k[0]]:.3f} (threshold {th[k[0]]:.3f})")
for target in (0.9, 0.95, 0.99):
    k = np.where(rc[:-1] >= target)[0]
    if len(k): print(f"   GBDT at recall {target}: precision {pr[k[-1]]:.3f}")
