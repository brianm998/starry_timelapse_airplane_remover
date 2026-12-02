# Learned horizon segmentation (ONNX) vs the shipped detectors

Research spike, task #1519. **Verdict: no-go for now** (revisit when the corpus is several times larger);
**TileClassifier: delete.** Nothing is shipped; star's product code is unchanged.

## Method

- Harness: `horizon_test_bench corpus-eval`, extended here with `--masks-dir <dir>` (scores precomputed masks
  `<dir>/<sample id>/<frame stem>.png`, white = sky, in place of the shipped detector; a missing mask fails the run; the
  temporal path is skipped and `results.json` records `method: precomputed-masks`) and `--dump-masks <dir>` (writes the
  shipped detector's dev masks). Tests: `CorpusEvalTests.testMasksDirWithPerfectMasksScoresPerfect`,
  `testMasksDirMissingMaskFailsTheRun`.
- Corpus: `/mammoth/star_horizon_test_data`, reduced frames, **dev split only**: 8 samples / 8 scene groups
  (5 moving = 47 frames, 3 stationary = 146 frames). All dev samples are `exact` precision, so there is no
  `approximate` category to report (`sky_miss`/`ground_leak` do not apply).
- **Holdout was not touched.** `tools/horizon_learned/common.py:dev_samples()` is the only corpus access and returns
  `split == "dev"` only; `--dump-masks` refuses holdout; no `corpus-eval` run here used `--split holdout` or `all`. Nothing
  was trained, tuned or chosen on holdout. The single holdout sample (1) is too small for aggregates to mean anything.
- Model: 4-level U-Net (16 base channels, 488,705 params), input 384x256 RGB, per-image 1-99.5 percentile stretch + sqrt,
  BCE + Dice, 40 epochs, flip/gamma augmentation, trained from scratch (no pretrained sky model was available offline on
  this machine; torch 2.2.2 is the newest with Intel-Mac wheels). Stationary samples contribute 12 frames each to training.
- **Out-of-fold**: scene groups are dealt into 4 folds; a frame is predicted only by the model that never saw its scene
  group. Each model trains on 6 scenes. Output is a per-column single-boundary mask (the best sky-above/ground-below split of
  the probabilities), matching what the scorer reads.
- Candidates: (a) `unet` alone; (b) `blend`: mean of U-Net probability and the shipped per-frame mask, an offline stand-in
  for "model as a prior to the DP/random-walker detectors" (not the real integration); (c) `tiles`: the CoreML
  `TileClassifier` on a 32 px grid of a 768-wide copy, sky = 1 - P(earth), same boundary fit.
- Baseline: the shipped detector. Moving frames: per-frame. Stationary samples: shipped runs the **temporal** path (median of
  the sample's frames), the per-frame row is what masks-mode can be compared with.
- Honest limits: 8 scenes is a small, noisy sample, and a masks run cannot reproduce the temporal path.

## Results (dev, `corpus-eval`, mean over samples; error in % of frame height)

| category | candidate | mean error | p95 error | columns off % | sky IoU |
|---|---|---|---|---|---|
| moving/per-frame/exact (5) | **shipped** | 0.771 | 3.64 | 15.8 | 0.990 |
| | unet | 0.698 | 3.27 | 9.4 | 0.992 |
| | blend | 0.869 | 3.61 | 16.2 | 0.989 |
| | tiles | 20.165 | 28.43 | 93.2 | 0.776 |
| stationary/per-frame/exact (3) | shipped per-frame | 10.921 | 16.87 | 31.0 | 0.873 |
| | unet | 2.055 | 5.49 | 12.9 | 0.976 |
| | blend | 10.928 | 16.79 | 30.7 | 0.873 |
| | tiles | 13.283 | 32.09 | 94.5 | 0.847 |
| stationary/temporal/exact (3) | **shipped (what ships)** | 1.325 | 8.31 | 7.8 | 0.985 |
| | (no masks-mode equivalent) | | | | |

Per stationary sample, mean error (shipped temporal / shipped per-frame / unet): aurora `p0-08_15_2026-a7riii-1`
0.06 / 29.72 / 5.76; `p0-09_16_2023-a7sii-1` 3.83 / 2.96 / 0.23; `p0-10_17_2026-fx3-1` 0.09 / 0.08 / 0.17.
Per moving sample the U-Net wins 3 of 5 and loses 2 (`p0-10_17_2026-a9-1` 0.11 -> 0.22, `p0-03_16_2024-a9-2` 0.40 -> 0.52).

Reading: the U-Net beats the shipped *per-frame* detector (the aurora sample is the whole gap on stationary frames) and is
within noise on moving frames (0.70 vs 0.77). Against what actually ships for stationary cameras (temporal, 1.33) it is
worse on average (2.06) because it breaks the aurora sample (5.8 vs 0.06) while repairing the one the temporal path
struggles with (a7sii, 3.8 -> 0.23). That complementarity is real but rests on two scenes. The blend does nothing: averaging with the
shipped mask just reproduces the shipped mask wherever the two disagree strongly, so the "prior" form gave no gain in this
approximation (a true prior inside the DP is untested).

## Costs

| | size | CPU, 384x256, onnxruntime 1.23 CPU provider |
|---|---|---|
| U-Net (ONNX, fp32) | 1.96 MB | 79.6 ms median on 1 thread, 10.3 ms on all cores (iMac Pro Xeon, 18 cores) |
| TileClassifier (CoreML) | 1.6 MB | 858 ms per frame via coremltools incl. decode (~24x16 = 384 tile calls) |

ONNX Runtime ships CPU wheels/binaries for Windows, Linux and macOS (x64 and arm64); on the Swift side stard would need a C
API binding and a per-platform native library in the installers, the main integration cost (not measured). CoreML is
macOS-only, so it cannot serve star-desktop on Windows/Linux.

## TileClassifier verdict: delete

- No call site: Grep of the repo for `TileClassifier` finds only its own definition
  (`StarCore/Sources/StarCore/TileClassifier.swift`); `tile_classifier.mlmodelc` is only a `.copy` resource in
  `StarCore/Package.swift`, and `train_tile_classifier.py` / `tile_extractor` only produce/consume its training data.
- CoreML-only (`#if canImport(CoreML)`): unusable on star-desktop's Windows/Linux stard.
- Measured as a coarse prior on dev: mean horizon error 20.2% (moving) and 13.3% (stationary) of frame height, 93-94% of
  columns off, vs 0.77% / 1.33% shipped; sky IoU 0.78 / 0.85. It also costs 858 ms per frame. A prior that is 15-25x worse than
  the detector it would guide helps nothing. (Tile size and scale were one untuned choice, 32 px on a 768-wide copy; the
  model was trained for 32x32 tiles, so a coarser grid is the only lever and cannot reach a few-row accuracy.)
- Deleting it removes a bundled 1.6 MB resource and an unmaintained macOS-only path. Follow-up (not done here): remove
  `TileClassifier.swift`, the Package.swift resource and `train_tile_classifier.py` (keep `tile_extractor` only if still wanted).

## Recommendation: no-go (for now)

- The one clear win (stationary/per-frame 10.9 -> 2.1) is on a path star does not use for stationary cameras; against
  the shipped temporal path the model is worse on average, better on a7sii, worse on aurora.
- On moving frames the gain (0.77 -> 0.70, p95 3.6 -> 3.3) is within what 5 scenes can show, and 2 of 5 get worse.
- Training data is the limit: 8 dev scenes, from-scratch model, 6 scenes per fold. The feedback loop (user horizon
  submissions into the corpus) is what would change this.
- Revisit when dev has roughly 30+ scene groups: rerun `tools/horizon_learned` (README there) with a pretrained
  sky-segmentation backbone, and a real prior inside the DP/random-walker detectors, scoring both paths. Gate: beat shipped
  by a clear margin on both moving and stationary (temporal) mean *and* p95, with no sample worse than 2x. Holdout aggregates
  once, only for the chosen candidate, with the owner's say.
- No integration follow-ups are proposed because the answer is no-go; the one cleanup follow-up is the TileClassifier removal above.
