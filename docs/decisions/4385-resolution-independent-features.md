# 4385 — Resolution independent classifier features

Several `OutlierGroupFeature` values are in raw pixels, or divide a length by an area, so the same
trail scores differently at 12, 24 and 61 MP.

- The shipped trees were trained on those values, so no existing feature changes.  Fifteen new ones
  are appended (`sortOrder` 35 to 49), which only refitted models use.
- Lengths are fractions of the frame diagonal and sizes fractions of the frame area.  Pixel distances
  used to compute a feature are multiplied by `FrameScale.factor`, the long side over 6000, so a
  6000x4000 frame computes them as the raw features do.
- Names: `...ByDiagonal` and `...ByArea` are divided by that; `...Scaled` only has its pixel
  distances scaled (`bunchCountScaled`, `numberOfNearbyOutliersScaled`, `neighborLine*ScoreScaled`).
- `lineIntensityScore` and `linePixelScore` are pixel sums that grow about linearly with a line's
  length, so they are divided by the diagonal.  The sums over a line's width only converge for thick
  lines: a 10 px bar and its 2x copy differ by about 6%.
- Not versioned: `maxHoughTransformCount` (Hough votes are not proportional to size),
  `surfaceAreaRatio` and `pixelBorderAmount` (pixel texture), and the features that are already
  ratios.  A group under 10 pixels still has no line at any frame size.
- Value files and labelled tables written before this have 35 values.  `LabelledOutlierTable` drops
  rows of the wrong width, so value files need regenerating.  The Python trainer reads both widths
  and fills the new columns with 0.

Detection thresholds, the small-group floor and the paint border are still raw pixels.  Changing them
changes output below 24 MP, so they are separate tasks with their own measurements.
