# 4727 — a per-frame Random Walker that fell below a backed seed

Task #4986. Builds on decision 4601.

## Decision

In the unguided per-frame detection (`Params.chainStairSteps` on, no prior):

- Where the chosen brush's walker is more than a seed band below the seed, the column takes the walker nearest the
  seed, if one is within a band of it and at least two of Otsu, SIOX, grad and tex are within half a band of the seed
  (`recoverFallenWalker`). DP does not count.
- A stretch of seed within 1px counts as degenerate from a seventh of the width (`flatSeedRunFraction`), not a fifth.

The temporal detector's guess and the guided (prior) path are unchanged, so `TemporalHorizonDetector.algorithmVersion`
stays 4, and `movingHorizonDetectionAlgorithmVersion` stays 2, as in decision 4601.

## Why

- The brush is chosen once for the whole width, by a score that measures only smoothness. On p0-05_16_2026-a9-3 the
  chosen radius fell to the water line on frames where a smaller one stayed on the shore.
- On p0-09_16_2023-a7sii-1 the flat part of DP's line under the mountain was just under a fifth of the width.

## Rejected

All measured on the dev split, per-frame p95 unless said.

- Dropping DP's near-flat line: the aurora sample went from 4% to 42%. DP is what holds it up.
- Dropping it only where two other methods disagree with it nearby: better on a7sii and a7riii, but a9-3 went from
  3.42 to 4.07, the aurora from 3.96 to 4.78 and 79a13e978e91cd05 from 1.92 to 2.69.
- The brush with most columns near the seed, or the nearest walker in every column: a7sii and the aurora worse.
- The nearest walker for every fallen column, with no backing: the aurora went from 3.96 to 4.39, where the seed is on
  cloud and the walker below it is right. Asking for backing within a whole band still gave 4.05 and a9-1 2.39.
- A smaller brush only, or only long fallen stretches: a9-3 gained almost nothing or the aurora still lost.
- A tenth of the width for a degenerate seed: the same result as a seventh.

The thresholds were chosen on the dev split.
