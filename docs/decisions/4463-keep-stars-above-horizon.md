# 4463 — stars just above the horizon

Tasks #4547 (CPU merge) and #4732 (GPU merges).

## Decision

- Warped neighbour ground that lands in the base frame's sky is not a sample of the star merge.
- A pixel of the composite is sky while at least 3 samples are left (the base frame and two neighbours), that is,
  while at most N-2 of the N warps put ground there. With fewer it takes the ground layer.
- The CPU merge and the Metal and WGSL fused aligned-merge kernels all do this: where the base frame is sky and a
  neighbour's warp reaches the pixel, the neighbour is a sample only if the mask sampled by that same warp is 255.
- `Config.starMergeExcludesWarpedGround` is the one switch, and it is horizon detection alone: the GPU setting does not
  matter. It is recorded with the stored merges under the same name, so merges made by a GPU run with the old envelope
  are rebuilt. The merge algorithm version does not change for the GPU half.
- The composite mask is still computed with the CPU warp, whichever merge ran. A GPU and a CPU warp can round a boundary
  pixel differently, so the two can disagree there by a pixel.

## Why

The envelope is the worst neighbour's: it handed a band of up to 33 px (42 MP) to the ground median, where stars are
outliers, although at most 4 of 9 samples were ground there. Letting the composite count alone, with the merge
unchanged, would have left ground in the median.

The GPU merge should keep the same stars as the CPU one. Computing the composite mask a second way for the GPU would not
be worth it for single boundary pixels under the composite's feather.
