# 2258: even-count median and borderBrightness bounds (measurement pending)

## Changed
- `borderBrightness` stays inside the frame and returns
  `PixelatedImage.borderBrightnessNoDimmerNeighbour` (1,000,000) where it was +inf or NaN.
  The constant is above every forest threshold (max 412.26), so those groups keep their tree path.
- The sigma-clipped median of an even kept count is the rounded mean of the two middle samples,
  `(a + b + 1) >> 1`, in every CPU kernel (`medianSelect` in `MedianMerge.hpp`), the Metal
  `sigma_clipped_median` and the WGSL one. `includeAll` is untouched (binary horizon masks).
- The verifier reads `selective.minFramesChangedByPlatform` (`macos`, `linux`, `windows`) and falls
  back to `minFramesChanged`; its report names the floor and platform used.

## Not yet done: the measurement
This session had no network, so `removal-measure.yml` and the three selective Gherkin legs were not
dispatched. `format_parity_*` in `gherkin/removal-thresholds.json` are still PROVISIONAL and
`minFramesChangedByPlatform` is not yet in `removal_tools/thresholds.json`. They are to be set from
the artifacts of those runs on this branch, with the run ids and raw numbers recorded here.

## Retraining
The forests in `StarDecisionTrees` were not regenerated. Any re-ship of the table models must be
trained on values regenerated (`regen_outlier_values.pl`) after this change.
