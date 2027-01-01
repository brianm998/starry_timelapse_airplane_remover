# 4747 — the per-frame DP seed is chosen by the edge it follows

Task #5004. Builds on decisions 4601 and 4727.

## Decision

In the unguided per-frame detection (`Params.chainStairSteps` on, no prior), `runDP` scores each grid candidate as
coverage * edge support, where edge support is the mean over the candidate's columns of the strongest vertical
Sobel response within a row of its line (`pib_dp_edge_support`). Before, it was coverage/2 + smoothness/2, so the
flattest candidate won whether or not it followed anything.

The temporal detector's guess and the guided (prior) path keep the old score, so their masks do not move:
`TemporalHorizonDetector.algorithmVersion` stays 4. `movingHorizonDetectionAlgorithmVersion` stays 2, as in
decisions 4601 and 4727. DP stays in the combine, and the combine's confidence is unchanged.

## Why not the temporal guess too

With the new score everywhere, p0-09_16_2023-a7sii-1's temporal mean error went from 0.069% to 0.153% and its
columns off from 0.2% to 3.6%.

## Rejected

All on the dev split, per-frame p95, measured before task #4986 landed. "Canny" is the fraction of columns with a Canny edge within 2 rows.

- coverage * Canny, alone, blended half and half with smoothness, or times smoothness: the a7riii aurora sample went
  from 3.96 to about 12.
- coverage * Sobel blended with smoothness, or times smoothness: a9-3 gained less (3.31 against 3.17).
- Sobel capped at a threshold, so that any clear edge counts fully: much the same as the plain mean, with one more
  number to choose.
- The old score among only the candidates within a fraction (0.3 to 0.9) of the best support: a low fraction changed
  nothing, a high one lost on the a7sii, a7riii or temporal numbers without clearing the a9-1 and 79a13 losses.
