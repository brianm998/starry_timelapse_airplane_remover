"""Column-order check: the shipped forests scored as they were trained and as they run.

outlier_data.csv is written in OutlierGroupFeature.allCases (declaration) order, but types.csv names
the columns in sortOrder order, and the generator reads column i as types[i]. linePixelScore is declared
26th and has sortOrder 34, so the last ten names are each one column off in the training data. At run
time a generated tree asks the group for a feature by name and gets the real one.

"trained" feeds each tree the column the generator saw under that name; "runtime" feeds it the column
that really holds that feature. Run from the directory holding data.npz (see load.py).
"""
import numpy as np
from sklearn.metrics import average_precision_score
import swift_forest as sf

SORT = sf.FEATURES                                   # types.csv / sortOrder order
i = SORT.index("lineIntensityScore") + 1
DECL = SORT[:i] + ["linePixelScore"] + SORT[i:-1]    # allCases order: what the columns really hold
assert sorted(DECL) == sorted(SORT)

d = np.load("data.npz")
full = d["full"]
names = [n.replace("-aurora-topaz-star-v-0_7_0-strong-outliers", "").replace("LRT_", "") for n in d["names"]]
X = np.nan_to_num(full[:, :35], nan=0.0, posinf=1e30, neginf=-1e30)
y, seq = full[:, 35].astype(int), full[:, 38].astype(int)
X_runtime = X[:, [DECL.index(n) for n in SORT]]     # column j now really holds feature SORT[j]

print("columns whose name and content differ:")
for j, n in enumerate(SORT):
    if DECL[j] != n:
        print(f"  column {j:2d}: named {n:28s} holds {DECL[j]}")


def line(tag, score, yy):
    p = score >= 0
    tp, fp, fn = int((p & (yy == 1)).sum()), int((p & (yy == 0)).sum()), int((~p & (yy == 1)).sum())
    prec = tp / (tp + fp) if tp + fp else 0.0
    rec = tp / (tp + fn) if tp + fn else 0.0
    print(f"  {tag:40s} prec {prec:.3f}  rec {rec:.3f}  AP {average_precision_score(yy, score):.3f}"
          f"  TP {tp} FP {fp} FN {fn}", flush=True)


for name, tag in (("2436760d", ".all"), ("f9f52500", ".isolated")):
    forest = sf.load_forest(name)
    for mode, data in (("trained", X), ("runtime", X_runtime)):
        sc = sf.forest_score(forest, data)
        print(f"== shipped {tag} forest, columns as {mode}")
        line("all sequences", sc, y)
        for s in sorted(set(seq)):
            line("  " + names[s], sc[seq == s], y[seq == s])
