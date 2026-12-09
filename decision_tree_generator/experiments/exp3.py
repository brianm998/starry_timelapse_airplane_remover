"""Do cross-frame track features add to the stored 35 features? Held-out-sequence GBDT, whole sequences."""
import numpy as np, lightgbm as lgb, track, swift_forest as sf
from sklearn.metrics import average_precision_score
import exp_common as ec
names = ["a7sii2", "fx32", "a7riiia2", "a92"]
D = {}
for n in names:
    d = np.load(f"seq_{n}_trk.npz"); rows, tf = d["rows"], d["tf"]
    m = rows[:, 4] == 1                                   # has a stored feature row
    D[n] = (np.nan_to_num(rows[m, 13:48], nan=0, posinf=1e30, neginf=-1e30), tf[m], rows[m, 2].astype(int), rows[m, 10])
    print(n, "groups", len(rows), "with features", int(m.sum()), "removes", int(D[n][2].sum()))
sets = {"isolated (26)": (ec.ISO, False), "all (35)": (ec.ALL, False), "isolated + track": (ec.ISO, True), "all + track": (ec.ALL, True),
        "track only": ([], True)}
res = {k: [] for k in sets}
for held in names:
    tr = [n for n in names if n != held]
    print(f" held out {held}: test removes {D[held][2].sum()} of {len(D[held][2])}")
    for k, (feats, use_t) in sets.items():
        def mk(n):
            X, T = D[n][0][:, feats], D[n][1]
            return np.hstack([X, T]) if use_t else X
        Xtr = np.vstack([mk(n) for n in tr]); ytr = np.concatenate([D[n][2] for n in tr])
        m = lgb.LGBMClassifier(n_estimators=400, learning_rate=0.05, num_leaves=63, min_child_samples=40, subsample=0.8,
                               subsample_freq=1, colsample_bytree=0.8, verbose=-1, n_jobs=12).fit(Xtr, ytr)
        sc = m.predict_proba(mk(held))[:, 1]; y = D[held][2]; px = D[held][3]
        p = sc >= 0.5
        tp, fp, fn = (p & (y == 1)).sum(), (p & (y == 0)).sum(), (~p & (y == 1)).sum()
        prec, rec = tp / max(tp + fp, 1), tp / max(tp + fn, 1)
        ap = average_precision_score(y, sc)
        res[k].append((ap, 2 * prec * rec / max(prec + rec, 1e-9)))
        print(f"   {k:18s} AP {ap:.3f}  prec {prec:.3f} rec {rec:.3f}  pixel-weighted rec {px[p & (y==1)].sum()/px[y==1].sum():.3f}", flush=True)
        if k == "all + track":
            imp = m.booster_.feature_importance(importance_type="gain"); nm = [sf.FEATURES[i] for i in feats] + track.TRACK_NAMES
            top = np.argsort(-imp)[:8]; print("      top gain:", [(nm[i], round(100 * imp[i] / imp.sum(), 1)) for i in top])
print("== mean over held-out sequences")
for k in sets:
    print(f"  {k:18s} AP {np.mean([r[0] for r in res[k]]):.3f}  F1 {np.mean([r[1] for r in res[k]]):.3f}")
