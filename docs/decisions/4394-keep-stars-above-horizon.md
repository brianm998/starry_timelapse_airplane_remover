# 4394 — stars just above the horizon

Task #4547.

## Decision

- Warped neighbour ground that lands in the base frame's sky is not a sample of the star merge.
- A pixel of the composite is sky while at least 3 samples are left (the base frame and two neighbours), that is,
  while at most N-2 of the N warps put ground there. With fewer it takes the ground layer.
- `Config.starMergeExcludesWarpedGround` is the one switch, and it is recorded with the stored merges. It first
  covered the CPU merge only; decision 4462 extended it to the Metal and WGSL fused merges.

## Why

The envelope is the worst neighbour's: it handed a band of up to 33 px (42 MP) to the ground median, where stars are
outliers, although at most 4 of 9 samples were ground there. Letting the composite count alone, with the merge
unchanged, would have left ground in the median.
