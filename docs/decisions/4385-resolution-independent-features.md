# 4385 — Resolution independent classifier features

Several `OutlierGroupFeature` values are in raw pixels, or divide a length by an area, so the same
trail scores differently at 12, 24 and 61 MP.

- The shipped trees were trained on those values, so no existing feature changes.  Fifteen new ones
  are appended (`sortOrder` 35 to 49), which only refitted models use.
- Lengths are fractions of the frame diagonal and sizes fractions of the frame area.  Pixel distances
  used to compute a feature are multiplied by `FrameScale.factor`, the long side over 6000, so a
  6000x4000 frame computes them as the raw features do.
- Names: `...ByDiagonal` and `...ByArea` are divided by that (the line scores as below); `...Scaled` only has its pixel
  distances scaled (`bunchCountScaled`, `numberOfNearbyOutliersScaled`, `neighborLine*ScoreScaled`).
- `lineIntensityScoreByDiagonal` and `linePixelScoreByDiagonal` are not the raw scores divided.  The
  raw weight `1/d^2`, capped inside 1 px, is so sharp that where the line falls between pixel rows
  moved a 1x/2x pair by more than 5% (on arm64, not on x86_64).  Their weight is
  `1/(1 + (d/(4*factor))^2)`, and the sum is divided by the diagonal and by `factor`.
- Not versioned: `maxHoughTransformCount` (Hough votes are not proportional to size),
  `surfaceAreaRatio` and `pixelBorderAmount` (pixel texture), and the features that are already
  ratios.  A group under 10 pixels still has no line at any frame size.
- Value files and labelled tables written before this have 35 values.  `LabelledOutlierTable` drops
  rows of the wrong width, so value files need regenerating.  The Python trainer reads both widths
  and fills the new columns with 0.

Detection thresholds, the small-group floor and the paint border are still raw pixels.  Changing them
changes output below 24 MP, so they are separate tasks with their own measurements.
