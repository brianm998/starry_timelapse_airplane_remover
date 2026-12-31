# Outlier classifier trainer

Developer tooling: turns the labelled outlier table into a held-out-sequence report
and model files star loads as data. Python 3.12+, LightGBM; star gains no dependency.

LightGBM's macOS wheel needs `libomp.dylib` (`brew install libomp`; already in `/usr/local/lib` on the
owner's Mac). If `import lightgbm` fails, stop and fix that; do not swap the learner.

## Run

```
cd decision_tree_generator/trainer
uv sync
uv run python train.py --table labelled.csv --out-dir out
uv run python train.py --table labelled.csv --legacy-dir /path/to/legacy --negative-every 50 --out-dir out
uv run python train.py --synthetic-fixture fixtures     # regenerates the checked-in fixture
uv run pytest -v && uv run ruff check
```

`labelled.csv` is written by `outlier_feature_data_classifier --output`: header
`sequence,frame,group,label,source` plus one column per `OutlierGroupFeature`; `label` 1 = remove.
Fewer than two sequences exits non-zero (a report needs a held-out sequence).

* Report (`report.md`, `report.json`): for each sequence, train on the others and predict it; rows,
  removals, precision, recall, F1 (at the chosen decision threshold) and average precision, and their means,
  for `all` and `isolated`. A random row split is never used: the same airplane would land on both sides.
* Thresholds come from the pooled out-of-fold predictions: `decisionThreshold` maximises F1;
  the `all` model's `trashThreshold` is half its decision threshold (it is not used at run time).
  The `isolated` model is a pre-filter, so its `trashThreshold` is chosen jointly with the `all` model:
  the largest isolated probability that loses at most `--trash-loss` (default 0.005) of the removals the
  `all` model gets right on held-out sequences. The report states the keep rows thrown away, the right
  removals lost and the wrong removals dropped at that threshold (`jointTrash` in `report.json`).
* Final fit: every table row, or `--legacy-dir` rows instead (a directory with headerless
  `positive_data.csv` and `negative_data.csv`, one value per feature in declaration order; the names file is never read).
  Tables and files with only the first 35 features are still read, the rest as 0.
  `--negative-every N` keeps every Nth keep row with weight N (also in the report's training folds).
* Learner flags: `--trees 400 --leaves 63 --learning-rate 0.05 --min-child-samples 40
  --row-subsample 0.8 --column-subsample 0.8 --seed 1996`, `use_missing` off.
* Output: `outlier_all.json`, `outlier_isolated.json`, and `outlier_<type>_parity.json` per model (200 rows;
  NaN and infinities appear as the strings `"nan"`, `"inf"`, `"-inf"`). The checked-in
  `fixtures/synthetic_all*.json` has only finite numbers (some beyond 1e30).

## Before shipping a model

The held-out report and A/B score only against hand labels. Before copying `outlier_*.json` into
`StarCore/Sources/StarCore/Resources/Classifiers`, rebuild the release cli and `star-removal-verify` and run
`gherkin/measure-classifier.sh <out-dir>`: the table arm must hold 42/42 pins in all three cases and at most
25,000 px changed outside the labelled trails (decision 2162 reverted the first models for failing exactly these).

## Model file, version 1

```
{ "version": 1, "name": "<text>", "treeType": "all" | "isolated",
  "features": ["size", ...],        names the trees index into; only features some split uses
  "decisionThreshold": 0.41,        probability that maps to score 0
  "trashThreshold": 0.02,           probability that maps to score -0.5
  "trees": [ { "feature": [..], "threshold": [..], "left": [..], "right": [..], "value": [..] } ] }
```

* Inputs are sanitised first: NaN becomes 0, then clamp to +-1e30.
* A tree starts at node 0. At node n go to `left[n]` when `x[feature[n]] <= threshold[n]`, else `right[n]`.
  A child `c >= 0` is a node; `c < 0` is leaf `~c` (`-c - 1`) with output `value[~c]`. A tree with no split
  has empty node arrays and one value.
* raw = sum of the tree outputs; p = 1 / (1 + exp(-raw)).
* score in -1...+1, t = trashThreshold, d = decisionThreshold (0 < t < d < 1): `p <= t` gives
  `-1 + 0.5 p / t`; `t < p <= d` gives `-0.5 + 0.5 (p - t) / (d - t)`; `p > d` gives `(p - d) / (1 - d)`.
  star removes a blob when score > 0 and treats score <= -0.5 as trash.

Parity file: `{ "rows": [[values in declaration order, all features or the first 35]], "raw": [..], "probability": [..], "score": [..] }`.

## Refitting on star 1.0 blobs

`overlap_table.py` builds a labelled table of 1.0 blobs: each blob a run found is labelled `remove` when it
covers pixels of a 0.7.0 labelled-remove blob (source `overlap-remove`), `keep` when it covers only labelled-keep
pixels (`overlap-keep`), and is left out when it covers nothing (`--include-unlabelled` keeps it as source `none`,
label 0), `--include-trashed` also labels the blobs in `dust.bin`. It prints counts per sequence, label and source and the labelled removals no 1.0 blob touches. Train
with `train.py --table`; `score_models.py` scores the first models on the same rows and lists the 12 to 22 px
blobs. Pytest: `tests/test_overlap_table.py`.

`compare_forests.py` puts the forests that ran and the refit's held-out predictions side by side on those rows
(precision and recall per sequence, mean and pooled). `scripts/exit/s4760-manual.sh` runs the whole refit on the four
labelled sequences, from frames to the removal gate.
