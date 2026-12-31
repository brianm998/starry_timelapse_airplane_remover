# 4513 — how the refit trail classifier's decision threshold is chosen

Written before the rule was scored (#4554; the owner asked for one rule, fixed in advance).

## Why

The first full run failed the held-out condition: pooled precision 0.535 against the forests' 0.689. Its decision
threshold (0.9062) was the F1 maximum over all four sequences' held-out scores, the sequence being scored included.

## The rule

For each held-out sequence, the decision threshold is what `train.choose_thresholds` (the F1 maximum, the trainer's
existing rule) returns on the saved held-out scores and labels of the other three sequences, pooled. The sequence is
then scored with it. The isolated trash threshold stays the one the run saved (0.008357).

The threshold a model would ship with is the same function on all four sequences.

## Pass condition

Unchanged: the refit has higher precision and higher recall than the forests, both pooled and as the mean over
sequences. No second rule is tried if this one fails.

## Known limits

The other three sequences' scores come from models whose training rows include the scored sequence, and the trash
threshold was chosen with all four. Both favour the refit, and only slightly.

## Result: not passed (scored once, 2026-12-31)

| sequence | threshold | forests precision | forests recall | refit precision | refit recall |
|---|---|---|---|---|---|
| a7sii-2 | 0.926 | 0.966 | 0.342 | 0.997 | 0.417 |
| fx3-2 | 0.917 | 0.757 | 0.223 | 0.960 | 0.458 |
| a7riiia-2 | 0.948 | 0.914 | 0.380 | 0.997 | **0.279** |
| a9-2 | 0.297 | 0.359 | 0.190 | **0.037** | 0.630 |
| mean | | 0.749 | 0.284 | **0.748** | 0.446 |
| pooled | | 0.689 | 0.294 | **0.077** | 0.436 |

No model ships. No other rule was tried.

## Why a9-2 loses precision (diagnosis, not a candidate rule)

* **Base rate.** 1.3% of a9-2's rows are removals, against 9% to 39% elsewhere. A threshold taken from the other three
  is far too low for it (0.297). The fold model that scores a9-2 is trained on only 115,430 rows.
* **Ranking is not the problem at the top.** On a9-2 alone, the refit has precision 0.99 at the forests' recall, and
  recall 0.38 at the forests' precision. The other sequences' scores do not say where that threshold is.
* **Blobs.** At 0.906, 79% of a9-2's false positives are in frames 400 to 999, which have over 100,000 keep blobs per
  100 frames. The median false positive is about 47 pixels and round. In a random sample of 24, most are stars seen
  through moving cloud: visible in one frame and hidden in a neighbouring one.
* **Trash.** 81% of the false positives are blobs the forests' isolated model had trashed. The refit's isolated trash
  threshold (0.0084) lets them reach the second model.
* **Labels.** Labels line up with today's frames where checked. One of the 24 sampled false positives is a real trail
  labelled keep, and a few sampled true positives are dots that only overlap a labelled-remove blob. Neither explains
  the loss.

Sample sheets and the table: `/Volumes/qp/star-threshold-4554/` on pronghorn.
