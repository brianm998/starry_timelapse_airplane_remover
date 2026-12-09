# Classifier experiments, 2026-12-06 and 07

Throwaway measurement scripts behind `plans/OUTLIER_CLASSIFIER_PROPOSAL.md`. They are evidence, not product code:
nothing builds or tests them, and the data paths are the owner's volumes.

Environment (not checked in): `uv venv --python 3.12 venv`, then
`uv pip install --python venv/bin/python numpy scikit-learn lightgbm polars tifffile imagecodecs pillow`.
Run each script from this directory; they read and write `.npz` files beside themselves.

| script | what it does | output kept in `results/` |
|---|---|---|
| `swift_forest.py` | parses the generated Swift trees in `StarDecisionTrees/` into node tuples and scores rows with numpy | (library) |
| `oldalgo.py` | numpy re-implementation of `DecisionTreeGenerator.swift`'s split rule and 8-tree forest | (library) |
| `load.py` | every 8th frame of each labelled sequence on `/mnt/branch/star_validated`, with sequence and frame kept → `data.npz` | |
| `exp1.py` | label provenance, the shipped forests, random-split vs held-out-sequence, generator vs CART / random forest / boosting | `exp1_generator_vs_ensembles.log` |
| `exp2.py` | shipped forests and a boosted model on `/qp/star_validated/07_06_2025-big-{train,test}` (5.0M test rows) | `exp2_big_set.log` |
| `load2.py` | whole sequences: every blob's pixels from `outliers.bin` reduced to centroid, axis and extent, plus label and stored features → `seq_<name>.npz` | |
| `track.py` | cross-frame linking of streak-shaped blobs into tracks, with a sky-drift estimate → `seq_<name>_trk.npz` | `track_*.log` |
| `exp3.py` | held-out-sequence boosting with and without the track features | `exp3_track_features.log` |
| `exp4.py` | the column-order bug: the shipped forests scored on the columns they were trained on and on what they get at run time | `exp4_column_order.log` |
| `exp5.py` | exp1's isolated-set comparison and feature importance redone with corrected column names | `exp5_corrected_names.log` |
| `build_table.py` | read-only Python mirror of StarCore's `LabelledOutlierTable`: writes `labelled.csv` for the four identity sequences without a build | |
| `fit_compare.py` | each table sequence held out of both the table and the big legacy set (its rows found by value); writes both candidate model sets | `trainer/models/compare.md` |
| `oof_analysis.py` | those held-out predictions beside the shipped forests as they run, and the pre-filter trade-off | `trainer/models/analysis.md` |
| `finalize_models.py` | picks the all model (table) and isolated model (big), sets the trash threshold jointly, checks both against LightGBM | |
| `render.py` | contact sheets (frame t-1, t, t+1 crops and the blob mask) for looking at blobs; the labels go to a separate key file | |
| `ab_run.sh` | one arm of the end-to-end A/B: today's cli, `-c selective -w --keep-temp-files -s`, over a copied window of frames, with `STAR_CLASSIFIER=legacy` or the shipped models | |
| `ab_score.py` | scores a run against the 0.7.0 hand labels of the same frames by pixel overlap | |
| `ab_summary.py` | every window, both arms, one markdown table | `trainer/models/ab.md` |
| `ab_missed.py` | the labelled removals a run never detected, by size and height in the frame | |
| `ab_verify.py` | for a `-W` run: the run's scores against the Python evaluator, and today's feature values against 0.7.0's | |
| `ab_render.py` | contact sheets of the blobs a run removed that the labels call keep, or do not cover | |

`fit_compare.py`, `oof_analysis.py` and `finalize_models.py` run from `decision_tree_generator/trainer` (they import
`train.py`); `ab_verify.py` needs `starmodel.py` from there on `PYTHONPATH`. All of these ran on marmot, not on the iMac Pro.
There LightGBM needs `DYLD_FALLBACK_LIBRARY_PATH` set to scikit-learn's bundled `.dylibs` folder, passed with `env`
after any `nohup` or `nice` (system tools strip `DYLD_*`).

Traps:

- `--keep-temp-files` keeps every intermediate image: 8 GB for 50 frames at 12 MP, 16 GB at 24 MP, 47 GB at 42 MP.
  The first A/B batch left them in place and filled marmot's disk for three minutes. `ab_run.sh` now deletes them
  when a run ends and refuses to start under 60 GB free.
- The cli does not log which classifier it chose: `registerOutlierClassifiers` logs before the log handlers exist.
  `ab_verify.py` is how the A/B confirmed the table models ran.
- A 1.0 blob is not a 0.7.0 blob: 1.0 links the pieces of a trail into one sparse blob that can span the frame, so
  no blob pairs up pixel for pixel across versions and the feature values differ widely. Compare by overlap.

- `types.csv` names the last ten feature columns one place off (rows are written in declaration order, the names in
  `sortOrder` order; `linePixelScore` is declared 26th with `sortOrder` 34). `swift_forest.FEATURES` is the `types.csv`
  order, right for scoring the forests as trained; `exp_common.F` is what each column holds. The exp1 and exp3 logs
  predate the finding: their isolated subsets and the names of those ten features are off by one column.
- Piping a script through `grep` or `tee` hides everything until it exits. Redirect to a file.
- `/mnt/branch` is an AFP share: about 0.2 s per small file. `load.py` took 25 minutes.
- Only four sequences there carry the current 35 features per frame; the others hold 25-feature rows from 2024.
- `track.py` links in raw frame coordinates. Its sky-drift estimate only held up on fx3-2; treat its recall as a
  lower bound, not as what a tracker in star-aligned coordinates would do.
