# 4492 — the temporal horizon under a dim, fading low sky

Task #4772.

## Decision

A column of the temporal median whose sky and ground levels differ by less than `scaleDivisor * minimumScale`
(0.2 log units, the range where the refiner's logistic sits at its floor) has its guess moved to the sharpest
step within the corridor, and its levels are measured again from there (`HorizonBoundaryRefiner.anchoredGuess`).
Columns with more contrast are untouched. `TemporalHorizonDetector.algorithmVersion` is 4, so static masks are
rebuilt.

## Why

On p0-05_29_2022-a7sii-3 the first guess was about 70 working rows high over the left third of the frame. Both
reference bands then lay in the sky, the levels differed by 0.05-0.1, and the line followed the sky's own gradient
up to 140 rows above the ridge. Where the levels cannot tell sky from ground they cannot judge the guess either,
but the ridge still shows as a sharp step.

The threshold is not a new constant: below it the logistic's width no longer follows the column's contrast.

## Rejected

- Weighting each column's region cost by its contrast, leaving the guess alone: the line still left the ridge,
  because the corridor and the levels stayed centred on the wrong row.
- A stricter crown threshold: the error is already in the dynamic programme's line, before the crown raise.
