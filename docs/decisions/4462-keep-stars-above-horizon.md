# 4462 — stars just above the horizon

Tasks #4547 (CPU merge) and #4730 (GPU merges).

## Decision

- Warped neighbour ground that lands in the base frame's sky is not a sample of the star merge.
- A pixel of the composite is sky while at least 3 samples are left (the base frame and two neighbours), that is,
  while at most N-2 of the N warps put ground there. With fewer it takes the ground layer.
- The fused GPU kernels (Metal `aligned_merge_*`, WGSL `aligned_main`) take the base frame's sky mask and apply the
  CPU rule: where the mask is 255 and a neighbour's mask, sampled with that neighbour's warp tap, is under 255, the
  neighbour is a miss.
- `Config.starMergeExcludesWarpedGround` is the one switch, and it is recorded with the stored merges. It is
  `horizonDetectionEnabled`, whichever merge runs. The composite uses the envelope of the warped horizons only with
  horizon detection off.
- Merges a GPU made before #4730 are recorded `mergeExcludesWarpedGround = false` and are rebuilt. The merge
  algorithm version stays 3, so CPU-made merges are kept.

## Why

The envelope is the worst neighbour's: it handed a band of up to 33 px (42 MP) to the ground median, where stars are
outliers, although at most 4 of 9 samples were ground there. Letting the composite count alone, with the merge
unchanged, would have left ground in the median.

## Trade-off

The composite mask (`ia_star_sky_mask`) warps on the CPU. The GPU kernels' warp differs from OpenCV's at a small
fraction of fractional positions, so a pixel on the edge of a warped ridge can be counted differently by the two.
