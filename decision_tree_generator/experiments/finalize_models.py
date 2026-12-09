"""Assemble the two models to ship from fit_compare.py's output.

  all       the table-trained model (held-out AP 0.55 pooled, against 0.44 for the big-trained one)
  isolated  the big-trained model (better on held-out sequences in every view)

The isolated model is only used as a pre-filter: a blob whose score is at or below the trash level never
reaches the all model. So its trash threshold is chosen jointly: the largest isolated probability that
loses at most LOSS of the removals the all model gets right on held-out sequences. (The trainer's own rule,
"keep 99.5% of labelled removals", throws away almost nothing: the hardest few percent of labelled removals
score like junk.)

Run from decision_tree_generator/trainer:   uv run python ../experiments/finalize_models.py out
"""
import json, sys
from pathlib import Path

import numpy as np

sys.path.insert(0, ".")
import starmodel  # noqa: E402

LOSS = 0.005
root = Path(sys.argv[1])
o = np.load(root / "oof.npz")
y = o["label"].astype(int)
out = root / "final"
out.mkdir(exist_ok=True)
m_all = json.loads((root / "table/outlier_all.json").read_text())
m_iso = json.loads((root / "big/outlier_isolated.json").read_text())
pa, pi = o["all_table"], o["isolated_big"]
removed = pa > m_all["decisionThreshold"]
right = removed & (y == 1)
wrong = removed & (y == 0)
values = np.sort(pi[right])
budget = int(np.floor(LOSS * right.sum()))
t = float(values[budget])  # rows with p < t are trash: exactly `budget` right removals are lost
trash = pi < t
print(f"trash threshold {t:.6g}: loses {int((trash & right).sum())} of the all model's {int(right.sum())} right removals; "
      f"throws away {100*trash[y == 0].mean():.1f}% of keep rows; keeps {100*(~trash[y == 1]).mean():.1f}% of labelled removals; "
      f"drops {100*(trash & wrong).sum()/wrong.sum():.1f}% of the all model's wrong removals")
both = removed & ~trash
tp, fp, fn = int((both & (y == 1)).sum()), int((both & (y == 0)).sum()), int((~both & (y == 1)).sum())
print(f"two stages together on held-out rows: precision {tp/(tp+fp):.3f}, recall {tp/(tp+fn):.3f} "
      f"(removed right {tp}, removed wrong {fp}, missed {fn})")
assert 0 < t < m_iso["decisionThreshold"] < 1
m_iso["trashThreshold"] = t
m_all["name"] = "outlier-all 2026-12-08 (4 identity sequences)"
m_iso["name"] = "outlier-isolated 2026-12-08 (07_06_2025-big)"

for model, parity_path in ((m_all, root / "table/outlier_all_parity.json"), (m_iso, root / "big/outlier_isolated_parity.json")):
    stem = "outlier_" + model["treeType"]
    parity = json.loads(parity_path.read_text())
    rows = np.array([[float(v) for v in r] for r in parity["rows"]])  # float() reads the "nan"/"inf" strings
    ev = starmodel.evaluate(model, rows)
    d_raw = float(np.max(np.abs(ev["raw"] - np.array(parity["raw"]))))
    d_p = float(np.max(np.abs(ev["probability"] - np.array(parity["probability"]))))
    finite = all(np.isfinite(tr["threshold"]).all() and np.isfinite(tr["value"]).all() for tr in model["trees"])
    print(f"{stem}: {len(model['trees'])} trees, {len(model['features'])} features, decision {model['decisionThreshold']:.6f}, "
          f"trash {model['trashThreshold']:.6g}; max |raw - LightGBM| {d_raw:.2e}, max |p - LightGBM| {d_p:.2e}; "
          f"all numbers finite: {finite}")
    assert d_raw < 1e-9 and d_p < 1e-9 and finite
    parity["score"] = [float(v) for v in ev["score"]]
    (out / f"{stem}.json").write_text(json.dumps(model) + "\n")
    (out / f"{stem}_parity.json").write_text(json.dumps(parity) + "\n")
print("FINAL-DONE")
