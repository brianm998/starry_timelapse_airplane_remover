"""Read fit_compare.py's out-of-fold predictions beside the shipped forests on the same rows.

For every row of the labelled table this has a probability from a model that never saw the row's sequence
(table-trained and big-trained, all and isolated). The shipped forests are scored on the same rows the way
they run: each tree gets the real feature it asks for by name (see exp4.py for why that is not how they were
trained). Two questions: how the final decision compares (all models), and how much of the junk the isolated
model can throw away while keeping nearly every removal (the "trash" pre-filter).

Run from decision_tree_generator/trainer:
    uv run python ../experiments/oof_analysis.py --table labelled.csv --oof out/oof.npz
"""
import argparse, sys
from pathlib import Path

import numpy as np
from sklearn.metrics import average_precision_score

sys.path.insert(0, ".")
sys.path.insert(0, str(Path(__file__).resolve().parent))
import train  # noqa: E402
import starmodel  # noqa: E402
import swift_forest as sf  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("--table", type=Path, required=True)
ap.add_argument("--oof", type=Path, required=True)
args = ap.parse_args()

table = train.read_table(args.table)
y = table.label.astype(int)
o = np.load(args.oof)
names = [str(n).replace("-aurora-topaz-star-v-0_7_0-strong", "").replace("LRT_", "") for n in o["names"]]
seq = o["sequence"]
assert (o["label"] == y).all()
x = starmodel.sanitise(table.x)
# column j of x_runtime holds the real feature the trees call sf.FEATURES[j]
x_runtime = x[:, [starmodel.FEATURES.index(n) for n in sf.FEATURES]]


def prf(pred, yy):
    tp, fp, fn = int((pred & (yy == 1)).sum()), int((pred & (yy == 0)).sum()), int((~pred & (yy == 1)).sum())
    p = tp / (tp + fp) if tp + fp else 0.0
    r = tp / (tp + fn) if tp + fn else 0.0
    return p, r, (2 * p * r / (p + r) if p + r else 0.0), tp, fp, fn


def decision_table(title, score, threshold):
    print(f"\n### {title}\n")
    print("| sequence | precision | recall | F1 | AP | removed right | removed wrong | missed |")
    print("|---|---|---|---|---|---|---|---|")
    for s, n in list(enumerate(names)) + [(-1, "all rows")]:
        m = (seq == s) if s >= 0 else np.ones(len(y), bool)
        p, r, f, tp, fp, fn = prf(score[m] > threshold, y[m])
        print(f"| {n} | {p:.3f} | {r:.3f} | {f:.3f} | {average_precision_score(y[m], score[m]):.3f} | {tp} | {fp} | {fn} |")


def recall_points(title, score):
    print(f"\n### {title}: precision at fixed recall (all rows pooled)\n")
    print("| recall | threshold | precision | removed wrong |")
    print("|---|---|---|---|")
    pos = np.sort(score[y == 1])[::-1]
    for r in (0.5, 0.6, 0.7, 0.8, 0.9):
        t = pos[int(np.ceil(r * len(pos))) - 1]
        pred = score >= t
        p = prf(pred, y)[0]
        print(f"| {r:.2f} | {t:.4f} | {p:.3f} | {int((pred & (y == 0)).sum())} |")


def trash_points(title, score):
    print(f"\n### {title}: junk thrown away while keeping removals\n")
    print("| removals kept | threshold | keep rows thrown away |")
    print("|---|---|---|")
    pos = np.sort(score[y == 1])[::-1]
    for r in (0.999, 0.995, 0.99, 0.98, 0.95):
        t = pos[int(np.ceil(r * len(pos))) - 1]
        print(f"| {100*r:.1f}% | {t:.6g} | {100*(score[y == 0] < t).mean():.1f}% |")


print(f"rows {len(y)}, removals {int(y.sum())}, keep rows {int((y == 0).sum())}")
print("\n## The final decision (all features)")
legacy_all = sf.forest_score(sf.load_forest("2436760d"), x_runtime)
decision_table("shipped .all forest as it runs (remove when score > 0)", legacy_all, 0.0)
for which in ("table", "big"):
    p = o[f"all_{which}"]
    d, _ = train.choose_thresholds(y, p)
    decision_table(f"new all model, trained on {which}, held-out sequences (remove when p > {d:.4f})", p, d)
    recall_points(f"new all model, trained on {which}", p)

print("\n## The isolated pre-filter")
legacy_iso = sf.forest_score(sf.load_forest("f9f52500"), x_runtime)
kept = legacy_iso > -0.5
print(f"\nshipped .isolated forest as it runs (trash when score <= -0.5): keeps {100*kept[y == 1].mean():.1f}% of removals, "
      f"throws away {100*(~kept[y == 0]).mean():.1f}% of keep rows")
for s, n in enumerate(names):
    m = seq == s
    print(f"  {n}: keeps {100*kept[m & (y == 1)].mean():.1f}% of removals, throws away {100*(~kept[m & (y == 0)]).mean():.1f}% of keep rows")
decision_table("shipped .isolated forest as it runs (remove when score > 0)", legacy_iso, 0.0)
for which in ("table", "big"):
    p = o[f"isolated_{which}"]
    d, _ = train.choose_thresholds(y, p)
    decision_table(f"new isolated model, trained on {which}, held-out sequences (remove when p > {d:.4f})", p, d)
    trash_points(f"new isolated model, trained on {which}", p)
print("\nANALYSIS-DONE")
