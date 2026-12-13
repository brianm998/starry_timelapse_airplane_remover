# Outlier classifier: what the decision tree generator leaves on the table, and what to build

A proposal and handoff, written 2026-12-06 on `develop` at `79935b429` (1.0.0) and revised the next day,
when the column-order bug was found. It assumes no memory of the session that produced it. Every number
was measured on those two days on the owner's hand-validated data unless it says *estimate*. The scripts and their raw output are in
`decision_tree_generator/experiments/` (see its README).

The classifier decides, for each blob of outlying pixels, remove or keep. It runs only in Selective mode
and in Automatic with Selective Auto Clean; plain Automatic does not use it.

## Summary

The owner asked four things: can LLMs build the training data, can the verdict become a class
(airplane, satellite, meteor, car, junk), can the generator itself be improved, and is there a better
classifier than a decision tree. The goals were more and better training data, better accuracy on new
sequences, per-class output and speed.

* **The forests in 1.0.0 are fed ten of their 35 features from the wrong columns.** The training files
  name the last ten feature columns one place off, so the trees learned thresholds for one feature and
  at run time test them against another. On the hand-labelled sample the `.all` forest finds 21% of
  removals as it runs, against 70% as it was trained. See "The column-order bug" below.
* **The learner is the cheapest win.** Trained on three sequences and scored on a fourth it never saw,
  the generator's algorithm reaches average precision 0.43; gradient boosting on the same rows and the
  same 35 features reaches 0.69. No new data is needed for that.
* **The current scores hide the problem.** The train/test split puts the same airplane on both sides,
  and the score is plain accuracy on data that is 151 keep rows to 1 remove row.
* **The shipped forests were trained on 3% of the labelled removals** (the small July 2025 set) and on
  the big validated set they find 27–29% of removals at 6–7% precision.
* **Training goes from hours to minutes** (9.3M rows in 8 minutes), and the model can ship as a data
  table instead of 340,000 lines of generated Swift.
* **The cross-frame cue is strong but needs a real tracker.** "Linked to a collinear partner on both
  sides at constant velocity" was 87–96% precise by itself on three of four sequences, but a crude
  linker covered only 15–38% of removals.
* **LLM labelling looks feasible.** In a blind test on 40 real blobs shown as three-frame crops, the
  model agreed with the hand labels on 38 with no false removals, and could tell strobing airplanes
  from uniform satellite streaks.
* **The hand labels have misses.** Of 20 keep-labelled blobs sitting on clean tracks, 6 were clearly
  real faint satellites or horizon airplanes.
* **Classes are blocked on data, not on the learner.** Boosting does multi-class natively and
  `trail_tools` already has the class enum and a label format.

Order, by payoff over risk:

| step | what | needs new data? | effort | expected result |
|---|---|---|---|---|
| 1 | boosted trees, held-out-sequence scoring, model shipped as data | no | about a week | AP 0.43 → ~0.69 on unseen sequences; training in minutes |
| 2 | training rows keep sequence, frame and blob id; regenerate features with the 1.0 pipeline | reuses old labels | days, plus machine time | honest scores; data that matches today's blobs |
| 3 | tracker in star-aligned coordinates; track-level LLM pre-labels with human review | yes | weeks | 4–7x fewer decisions per sequence; label misses surfaced |
| 4 | classes | from step 3 | after 3 | airplane / satellite / meteor / car / junk |

Tasks for steps 1 and 2 are filed; see the end. Steps 3 and 4 are outlined only.

## The column-order bug

Found on 2026-12-07 while checking the task list against the code; measured by
`experiments/exp4.py`.

* `OutlierGroup.decisionTreeValues()` (`OutlierGroup.swift:400`) writes a row's values in
  `OutlierGroupFeature.allCases` order, the order the cases are declared.
* `types.csv`, written beside it, names the columns in `sortOrder` order
  (`OutlierGroup.decisionTreeValueTypes`), and the generator reads column *i* as `types[i]`.
* The two orders were the same until commit `93ff4591e` (2025-07-06) added `linePixelScore`: declared
  26th, between `lineIntensityScore` and `borderBrightness`, with `sortOrder` 34.
* So in every training file since, ten names are one column off:

| column named | holds |
|---|---|
| `borderBrightness` | `linePixelScore` |
| `bunchCount` | `borderBrightness` |
| `medianBunchSize` | `bunchCount` |
| `maxBunchSize` | `medianBunchSize` |
| `neighborLineThetaScore` | `maxBunchSize` |
| `neighborLineRhoScore` | `neighborLineThetaScore` |
| `neighborLineSizeScore` | `neighborLineRhoScore` |
| `neighborLineBrightnessScore` | `neighborLineSizeScore` |
| `neighborLineDistanceScore` | `neighborLineBrightnessScore` |
| `linePixelScore` | `neighborLineDistanceScore` |

* A real frame confirms it: the column named `medianBunchSize` holds whole numbers from 1 to 774 (a
  count of bunches), and the column named `bunchCount` holds fractions below 0.1.
* The shipped forests were generated from this data on 2025-07-06 and 07. At run time a generated tree
  asks the blob for a feature by name and gets the real one, so those ten thresholds are applied to the
  wrong quantity.

The shipped forests on the every-8th-frame sample of the four identity sequences (329k blobs, 5,288
removals), fed the columns they were trained on and fed what they get at run time:

| forest | columns | precision | recall | AP |
|---|---|---|---|---|
| `.all` | as trained | 0.208 | 0.699 | 0.467 |
| `.all` | as it runs | 0.321 | 0.208 | 0.150 |
| `.isolated` | as trained | 0.183 | 0.673 | 0.353 |
| `.isolated` | as it runs | 0.214 | 0.383 | 0.163 |

Limits of that table: the sample overlaps the forests' training rows, so "as trained" is flattering,
and "as it runs" assumes 1.0 computes the same feature values the 0.7.0 data holds.

What it changes here:

* The learner comparison is untouched: every learner saw the same columns, whatever they were called.
* Comparisons on the isolated feature set were rerun with the right columns left out
  (`experiments/exp5.py`); the numbers below are the corrected ones.
* Feature names in the importance list are corrected.
* The isolated forest as trained used the column holding `neighborLineDistanceScore`, a
  neighbouring-frame feature, under the name `linePixelScore`. Remapping the shipped forests'
  inputs to "as trained" is therefore clean for `.all` and doubtful for `.isolated`.
* Task 1 fixes the order (`sortOrder` becomes declaration order, values and names come from one list),
  after which the 35-column files already on disk are named correctly by the code, though the
  `types.csv` files beside them stay wrong.

## The data

| where | what | rows |
|---|---|---|
| `/qp/star_validated/07_06_2025-big` | all validated sequences concatenated; `-train` and `-test` beside it | 49.9M keep, 331k remove |
| `/qp/star_validated/7_6_2025-small-test-train` | what the shipped forests were trained on | 303k keep, 10k remove |
| `/mnt/branch/star_validated/<sequence>-outliers/<frame>/` | per-frame feature rows, labels and blob pixels | 2.6M blobs, 42.5k remove (4 sequences) |

* The concatenated sets carry **no sequence, frame or blob id**. The identity exists at the source
  (`outlier_data.csv` has the blob id, the directory is the frame) and is dropped by
  `outlier_feature_data_classifier` and `condense_outlier_csv_files.pl`.
* Per-frame data with the current 35 features survives for four sequences only: a7sii-2 (02_18_2023),
  fx3-2 (03_16_2024), a7riiia-2 (07_15_2023) and a9-2 (12_22_2022). The other sequences on the share
  hold 25-feature rows from 2024. The three sequences `validated_sequences.json` lists under `/rp/tmp`,
  `/sp/tmp` and `/qp/tmp` are gone, and they held most of the 331k removal rows.
* Every label is `userSelected`, including those written by bulk GUI actions, so which labels a person
  actually looked at cannot be recovered.
* The data was produced by star 0.7.0. Whether 1.0 blobs differ enough to matter was **not checked**.

## Step 1: the learner

### What the generator does

* **One candidate threshold per feature**: the midpoint of the two class medians
  (`DecisionTreeGenerator.swift:858`). It never searches for the best threshold.
* **The rank ignores how many rows a split moves**: it is the positive fraction on one side minus the
  positive fraction at the node (`DecisionTreeGenerator.swift:937`), so a split that isolates three
  removals ranks above one that separates thousands.
* **Trees grow until every leaf is pure**, with no minimum leaf size and no pruning. Each shipped tree
  has 4,100–4,700 leaves for 313k training rows.
* **The forest is eight near-copies**: each tree is trained on 7/8 of the same rows, with every feature
  available, and the weights are all within 4% of each other.
* **The output is coarse**: leaves are +1 or -1, so the forest has 256 possible scores.
* **Evaluation**: `outlier_csv_split.pl` sends every 10th row in file order to the test set, and the
  score is accuracy. "Always keep" scores 99.3% on the big set.

### Measured: held-out sequences

Train on three of the four identity sequences, test on the fourth, every 8th frame (329k rows). The
generator's algorithm is a numpy re-implementation (`experiments/oldalgo.py`), checked against the
shipped trees' shape (3,433 leaves, depth 20, on comparable data).

| learner, all 35 features | AP | F1 |
|---|---|---|
| generator's algorithm, 8-tree forest | 0.43 | 0.40 |
| one standard tree (Gini, minimum leaf 20) | 0.46 | 0.38 |
| random forest, 100 trees | 0.70 | 0.58 |
| gradient boosting, 400 trees of 63 leaves | 0.69 | 0.58 |

AP is average precision: the area under the precision/recall curve, 1.0 is perfect.

| held-out sequence | generator AP | boosting AP |
|---|---|---|
| a7sii-2 | 0.61 | 0.76 |
| fx3-2 | 0.44 | 0.82 |
| a7riiia-2 | 0.57 | 0.70 |
| a9-2 | 0.08 | 0.47 |

* On a random 90/10 row split the same boosted model scores AP 0.83. The gap to 0.69 is what the
  current split hides.
* Dropping the six x/y position features costs nothing on average (AP 0.68) and helps a9-2 (0.47 →
  0.49), so the position features are not carrying real information across sequences.
* The isolated set (26 features, no neighbouring-frame features) gives AP 0.61 with boosting and 0.38
  with the generator.
* Most useful features by gain: `boundingBoxOverlapScore` 20%, `lineIntensityScore` 19%,
  `borderBrightness` 8%. The first is a neighbouring-frame feature. The five `neighborLine` scores
  carry 0.2–0.5% each.

### Measured: the shipped forests on the big set

`/qp/star_validated/07_06_2025-big-test`, 5.0M rows, 33,066 removals.

| model | precision | recall | AP |
|---|---|---|---|
| shipped `.all` forest (`2436760d`) | 0.067 | 0.294 | 0.135 |
| shipped `.isolated` forest (`f9f52500`) | 0.057 | 0.274 | 0.119 |
| boosting trained on big-train | 0.834 | 0.705 | 0.806 |

The forests are scored here on the columns they were trained on; as they run they do differently (see
"The column-order bug"). The comparison flatters boosting: it was trained on the other 90% of the same
sequences, while the shipped forests were trained on the small set. The held-out table above is the fair one. What this
table does show is how the shipped forests do across everything that was labelled. Even in
distribution, boosting reaches only 55% precision at 90% recall, so these per-blob features and these
labels have a ceiling.

### Speed

* **Training**: boosting on 9.3M rows took 477 s on 12 threads. The generator's own comment says eight
  trees at once run out of RAM on the big set and one at a time takes hours.
* **Runtime**: a blob costs about 90 node tests across the 8 trees. The cache in
  `OutlierGroup.decisionTreeValue(for:)` (`OutlierGroup.swift:442`) is commented out, so
  `medianBrightness`, which sorts the blob's pixels, is recomputed 7–9 times per blob and
  `maxBrightness` about 4 times.
* **Build**: `StarDecisionTrees` is about 340,000 lines of generated Swift (16 tree files and 2 forest
  classifiers), prebuilt per platform as a static library because it is slow to compile.

### What to build

A trainer that reads a labelled table, reports per held-out sequence, and writes the model as a small
JSON table; a table-driven evaluator in StarCore that computes each feature once and walks the arrays.
The model becomes data: no generated Swift, no prebuilt library to refresh, and a new model is a
resource file. The legacy forests stay linked until the owner is satisfied with an A/B.

The model file (version 1):

```
{ "version": 1, "name": "...", "treeType": "all" | "isolated",
  "features": ["size", ...],            // OutlierGroupFeature raw values, in column order
  "decisionThreshold": 0.41,            // probability that maps to score 0
  "trashThreshold": 0.02,               // probability that maps to score -0.5 (isolated model)
  "trees": [ { "feature": [..], "threshold": [..], "left": [..], "right": [..], "value": [..] } ] }
```

A node goes left when `x[feature] <= threshold`; a negative child index `c` is leaf `~c`; the raw score
is the sum of leaf values, the probability its sigmoid. The classifier's -1…+1 result is piecewise
linear through (0, -1), (trashThreshold, -0.5), (decisionThreshold, 0), (1, +1), so `> 0` still means
remove and the trash level in `Constants.swift` (-0.5 by default) keeps its meaning.

## Step 2: the data

1. Keep sequence, frame, blob id and label source in every exported row. Without them no honest test
   is possible and a mislabelled row cannot be traced back to a picture.
2. Regenerate blobs and features for the labelled sequences with the 1.0 pipeline, and carry the old
   labels across by pixel overlap between old removed blobs (`outliers.bin` plus
   `OutlierGroupPaintData.json`) and new blobs. *Not explored*: how different 1.0 blobs are, and how
   much machine time four Selective runs of 1,200–2,200 frames take.

## Step 3: tracks and LLM labelling (outline)

### The cross-frame cue

A 150-line linker (`experiments/track.py`): two streak-shaped blobs in frames up to two apart link when
each lies on the other's line, they point the same way, and the second is displaced along the line by
about a streak length. Links are joined into tracks.

| sequence | both sides + constant velocity: precision | recall of removals | removals with any link |
|---|---|---|---|
| a7sii-2 | 0.96 | 0.25 | 0.58 |
| fx3-2 | 0.87 | 0.38 | 0.74 |
| a7riiia-2 | 0.88 | 0.15 | 0.49 |
| a9-2 | 0.32 | 0.15 | 0.53 |

* Added to boosting, the track features gave AP 0.635 → 0.665 on the isolated set and 0.671 → 0.680 on
  the full set (held-out sequences, all 2.6M blobs). The isolated pair was run before the column-order
  bug was found, with two neighbouring-frame columns in the set by mistake, and was not rerun. `constVel` ranked second to fourth by gain on three
  folds.
* The linker's misses, in a 10-tile sample of unlinked removals: mostly strobing airplanes broken into
  separate dot blobs whose partners lie beyond the search distance, a few faint streaks, and one clear
  single-frame meteor-like streak. So "no partner" is mostly a linker limit, not evidence the object
  was in one frame only.
* In raw frame coordinates stars link to themselves and to neighbouring stars. The sky-drift estimate
  that stands in for star alignment only held up on fx3-2. A real tracker should work in star-aligned
  coordinates, join same-frame collinear fragments first, and search further along the line.
* a9-2 has about 790 blobs per frame, half of them streak-shaped, which is where the crude linker
  breaks down.

### LLM labelling

* **Blind test**: 40 blobs (20 remove, 20 keep, at least 40 pixels, from a7sii-2 and fx3-2), each shown
  as crops of frames t-1, t, t+1 and the blob mask, labels hidden. Agreement with the hand labels:
  38 of 40, with 18 of 20 removals found and no false removals. Small and size-filtered; a real
  measurement needs hundreds of blobs at the natural class ratio.
* **One decision per track** covered 4–7 labelled blobs with the crude linker.
* **Label misses**: of 20 keep-labelled blobs on both-sided constant-velocity tracks, 6 were clearly
  real moving objects (faint satellites, airplanes near the horizon at twilight). Tracks whose members
  disagree, or that are labelled keep, are a cheap review queue.
* **Free labels**: `star-trail-inject` draws airplanes, satellites and meteors into a clean sequence
  with an exact per-frame answer key (`trail_tools/Sources/RemovalCore/Labels.swift`).

The proposed loop: run the 1.0 pipeline with feature export on a new sequence; link blobs into tracks;
the current model scores every blob; confident tracks are labelled by the model, the uncertain band
goes to a vision LLM as three-frame crops, and the LLM's low-confidence answers and any disagreement
with the model go to a person, per track, not per blob.

## Step 4: classes (outline)

* By eye the classes separate: strobed or coloured dotted trails are airplanes, thin uniform streaks
  are satellites.
* Meteor against a satellite caught in one frame needs the track: one frame only, no partner along the
  line, brightness tapering at the ends.
* Cars need the horizon: below it, or at it and growing.
* `TrailClass` in `trail_tools` already has airplane, satellite, meteor and other.
* `RemoveReason` carries only keep or remove. A class touches StarCore, both `star.proto` copies, the
  daemon mapping, both clients and the catalogues.
* The existing 331k removal labels have no class, so class labels come from step 3 and from the
  injector.

## Beyond a decision tree

* **Boosted trees on the same features** are the tested answer: the largest gain for the least work.
* **Track-level classification** is where the owner's "same signal, similar path in neighbouring
  frames" lives. It is precise when it fires and needs the tracker in step 3 to fire often enough.
* **A small CNN on pixel crops was not tested.** It needs crops and class labels at scale, which step 3
  produces. It fits best as a second opinion on the uncertain band.

## Open decisions for the owner

1. **Python for training.** The trainer proposed here is Python with LightGBM, run offline as a separate tool; star itself gains no dependency. The alternative is a boosting implementation in Swift
   inside `decision_tree_generator`, which is several times the work.
2. **Which data the first shipped model is fitted on.** The big set has eight times the removals but no
   identity, so its model cannot be scored honestly; the four identity sequences can. Proposed: report
   from the four, fit the shipped model on the big set.
3. **Regenerating with 1.0** (the refit in the follow-up tasks below, #2479): which sequences, and how much machine time to spend.
4. **When the legacy forests and the generator's code generation are retired.** Not in this batch.
5. **Whether the forests in 1.0.0 get an interim fix** before the new models replace them. *Decided
   2026-12-07: no, wait for the new models.* Feeding the
   `.all` forest the columns it was trained on is a small wrapper and took its recall from 21% to 70% on
   the hand-labelled sample, with six times the false removals (14,076 against 2,331, most of them on a9-2). The `.isolated` forest is not a
   clean case, because as trained it used a neighbouring-frame feature.

## First models, 2026-12-08

Trained on marmot (the owner asked for heavy work to run there, not on the iMac Pro). Raw output is in
`decision_tree_generator/trainer/models/` (`compare.md`, `analysis.md`); the scripts are
`build_table.py`, `fit_compare.py`, `oof_analysis.py` and `finalize_models.py` in the experiments folder.

**The table.** 2,612,652 blobs, 42,534 removals, from the four identity sequences, written to
`/qp/star_validated/12_08_2026-identity4/labelled.csv` by a read-only Python mirror of
`LabelledOutlierTable` (so that nothing compiled on the iMac Pro and nothing was written to the share).

**Open decision 2, answered by measurement.** Every removal row of the table was found in the big July
2025 set by its feature values, so each sequence could be held out of both training sets:

| held-out, pooled over the four sequences | fitted on the table | fitted on the big set |
|---|---|---|
| all features, average precision | 0.55 | 0.44 |
| isolated features, average precision | 0.24 | 0.40 |

The big set helps the isolated model and hurts the all-features one, mostly on a7riiia-2 (0.72 → 0.52).
My reading, not tested: the three other sequences in the big set were made by star 0.7.1 and 0.7.2, one
with a different outlier setting, and the neighbouring-frame features shifted between those versions.
So the all model is fitted on the table and the isolated model on the big set.

**Against what ships.** All rows of the four sequences; the new models never saw the sequence they are
scored on, the shipped forests were trained on all four.

| final decision | precision | recall | removed right | removed wrong | missed |
|---|---|---|---|---|---|
| shipped `.all` forest as it runs | 0.32 | 0.20 | 8,549 | 17,801 | 33,985 |
| new all model | 0.67 | 0.49 | 20,862 | 10,264 | 21,672 |

| new all model, held out | precision | recall |
|---|---|---|
| a7sii-2 | 0.99 | 0.39 |
| fx3-2 | 0.74 | 0.66 |
| a7riiia-2 | 0.90 | 0.52 |
| a9-2 | 0.38 | 0.46 |

Recall is bought dearly past the chosen point: 60% recall costs four times the wrong removals, 70%
sixteen times.

**The isolated pre-filter.** A blob the isolated model scores at or below the trash level never reaches
the all model.

* The shipped isolated forest, as it runs, throws away 86% of keep rows and 42% of the labelled removals
  with them.
* The trainer's rule, "keep 99.5% of labelled removals", throws away under 1% of keep rows: the hardest
  few percent of labelled removals score like junk. That would send nearly every blob on to the
  expensive neighbouring-frame features.
* The threshold was instead chosen jointly: the largest one that loses at most 0.5% of the removals the
  all model gets right. At 0.0193 it throws away 81% of keep rows, loses 104 of 20,862 right removals,
  and drops 8% of the all model's wrong removals.
* Both stages together on held-out rows: precision 0.69, recall 0.49.

The models: `outlier_all.json` (400 trees, 34 features, decision threshold 0.839) and
`outlier_isolated.json` (400 trees, 25 features, trash threshold 0.0193), each reproducing LightGBM's
own scores on its 200 parity rows exactly.

**What this does not show.**

* The features are those star 0.7.0 computed. Whether 1.0 computes the same values was not checked.
* A different pre-filter changes which blobs exist when the neighbouring-frame features are computed,
  so the all model may see shifted inputs in a real run. Only an end-to-end run on a real sequence
  shows that.
* The joint threshold was picked on the same held-out predictions it is reported on.
* The trainer still has the 99.5% rule; it should learn the joint one.

The first two points are what the end-to-end A/B below was run for.

## End-to-end A/B, 2026-12-08

The owner asked for this before landing. Today's cli ran the blob stage (`-c selective`) over windows of
original frames from the four labelled sequences, once with the generated forests (`STAR_CLASSIFIER=legacy`,
which is what 1.0.0 does) and once with the new models, on marmot. Each run's keep and remove decisions were
scored against the 0.7.0 hand labels of the same frames by pixel overlap. Seven windows, 256 scored frames,
3,714 labelled removals; the full table, the method and the scripts are in
`decision_tree_generator/trainer/models/ab.md`.

| | labelled objects removed | blobs removed | right | wrong | on nothing labelled |
|---|---|---|---|---|---|
| generated forests, as 1.0.0 runs them | 320 of 3,714 (9%) | 465 | 148 | 244 | 73 |
| new models | 1,698 of 3,714 (46%) | 915 | 868 | 25 | 22 |

* **Five times the removals.** In every window with labelled removals the new models find more: 2.5 to 9
  times.
* **Far fewer wrong ones.** 238 of the forests' 244 wrong removals are in one cloudy a9-2 stretch with no
  labelled removals at all, where they remove pieces of cloud edge (180 to 3,000 pixels each, in the six
  looked at). The new models remove 3 blobs there.
* **Most of the new models' "wrong" removals are label noise.** All 47 that the labels do not back were looked
  at as contact sheets: 27 lie on a visible straight streak, 18 are 12 to 22 pixel blobs on a star core or
  noise (the real mistakes, 13 of them in the 42 MP window), 2 are unclear. One reading, by Claude.
* **The new models are what ran.** The cli does not log which classifier it chose, so it was checked from the
  output: each run score equals the Python evaluator's on the run's own feature row, to 1e-16.
* **No change in run time.** 16,304 against 16,203 CPU seconds over the seven windows.
* **Repeatable.** Four windows were run twice and every count matched.

What it showed that was not expected:

* **1.0's blobs are not 0.7.0's.** 1.0 links the pieces of a trail into one sparse blob that can span the
  frame; 0.7.0 kept compact pieces. No blob pairs up pixel for pixel across the versions, and most feature
  values differ widely on the loosely matched ones. The models were fitted on the old population and still
  work on the new one, but on matched blobs they remove 94 of 104 labelled removes from today's values
  against 104 of 104 from the 0.7.0 values. Fitting on 1.0 blobs is the obvious next gain.
* **Labels carry over by overlap.** The scoring already decides, for each 1.0 blob, whether it touches a
  labelled-remove blob, only labelled-keep blobs, or nothing. That is a labelled table for 1.0 blobs from
  the four hand-labelled sequences with no new hand labelling.
* **A quarter of the labelled removals have no blob at all in 1.0** (1,018 of 3,714): mostly pieces under
  100 pixels, and under 20 pixels in the 42 MP window. No classifier can remove those; the detector decides.
* **1.0 could not align a9-2 frames 1076 to 1125** ("no usable star alignment was found"), in either arm.

Not covered: the Gherkin removal check, which is the gap that let the regression below through (see the next section); Automatic with Selective Auto Clean (same classifiers, not run), the gui and the daemon (same
registration function, not run), the output frames themselves (the runs wrote none), and Linux or Windows.

## Shipped, reverted, and the gate, 2026-12-11

The models landed on 2026-12-08 (e9a89b2bb) and were reverted on 2026-12-11 (b29774494), because the Gherkin/cli
removal features went red with them. The record is `docs/decisions/2162-gherkin-removal-red-table-classifiers.md`.
The A/B above never ran those features, so nothing before the landing measured them.

Measured on marmot on 2026-12-11, on develop 9896569ae plus the reverted models, CPU path, with the features' own
verifier options:

| | generated forests | table models |
|---|---|---|
| pixels changed outside the trails (limit 25,000) | 6,214 | 43,289 |
| pins kept | 42 of 42, in all three cases | all but pin 00090-1 in the JPEG case (the 16-bit case removes it) |
| pass fraction, selective | 48 of 226 | 112 of 226 |
| pass fraction, automatic:true, JPEG | 84% | 95% |
| pass fraction, automatic:true, 16-bit | 83% | 94% |

* **The four biggest outside components** (24,363 px; LRT_00080 two, LRT_00096, LRT_00097) are each one sparse
  680 to 840 px removed blob on a real faint trail that is missing from the a7sii_10 labels, which claim to be
  complete. star repaints the blob's whole patch, so the area is about 8 times the blob. Without them the total is
  18,926 px, inside the limit. So most of the "regression" is missing labels, not wrong removals.
* **The JPEG pin loss** is a different matter and needs its own diagnosis (#2475, decision 2216, unmeasured): the
  all model scored the 3,154 px blob over pin 00090-1 at -0.12 on JPEG frames but removed it on the same frames as
  16-bit TIFF. Whether input precision, blob merge or an unstable feature causes it is not known yet;
  `scripts/exit/s2441-manual.sh` takes the measurement.

## Follow-up tasks

Filed in MASON on 2026-12-11, in this order:

| MASON | what | waits for |
|---|---|---|
| #2473 | Label the missing trails in the a7sii_10 labels | |
| #2474 | A gate script that runs the removal features' check against a classifier | |
| #2475 | Diagnose the lost pin 00090-1 in the JPEG case | |
| #2476 | Log which classifier a run chose (`registerOutlierClassifiers` logs before the cli's handlers exist) | |
| #2477 | Teach the trainer the joint trash-threshold rule (it still has "keep 99.5% of labelled removals") | |
| #2479 | Refit on 1.0 blobs, labels carried over by pixel overlap; the 12 to 22 pixel star-core blobs get a look too. Needs the four sequences run whole with `-c selective -w -W` (5,400 frames). Status: the table builder (`trainer/overlap_table.py`, tested) and the scorer for the first models (`trainer/score_models.py`) are written; the whole-sequence runs on marmot and the refit report are not done, no numbers exist | #2477 |
| #2480 | Re-ship the models | #2473, #2474, #2475, #2479 |
| #2478 | Housekeeping | |
| #2481 | This update | |

## Tasks for steps 1 and 2

Filed in MASON on 2026-12-07 after the owner approved the list and Python with LightGBM for the trainer.
Each waits for the one before it. None changes a user-visible string, so there are no catalogue keys; the
desktop client gets its classifier through `stard`, so the Swift and Kotlin clients change together.

| MASON | what | notes |
|---|---|---|
| #1995 | Labelled table with sequence, frame, blob id, label and source; fixes the column order | `sortOrder` becomes declaration order; values and names written from one list; the table builder lives in StarCore and `outlier_feature_data_classifier --output` calls it |
| #1996 | Trainer in `decision_tree_generator/trainer/` | held-out-sequence report, thresholds from out-of-fold predictions, version 1 model JSON, a checked-in synthetic fixture; no MASON suite yet because LightGBM needs libomp on the nodes |
| #1997 | `TableForestClassifier` in StarCore | loads and validates the JSON, evaluates it, pinned to the trainer by the fixture; `Resources/Classifiers/` ships through `StarResources` |
| #1998 | One registration function for the cli, gui and daemon | table models when both are shipped, otherwise the generated forests; `STAR_CLASSIFIER=legacy` keeps the forests |

Two design points settled while filing:

* `StarDecisionTrees` is a prebuilt static library that is not rebuilt when StarCore changes. So the new
  classifier does not add a case to `ClassifierType` or touch `NamedOutlierGroupClassifier`; it conforms to
  `OutlierGroupClassifier`, and #1998 widens the registry's type instead.
* #1998 lands before any model exists and falls back to the generated forests, so nothing changes for
  users until the model files are checked in.
