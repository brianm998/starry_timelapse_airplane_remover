# 4462 — the GPU star merges exclude warped ground too

Task #4730. Extends decision 4394.

## Decision

- The fused kernels (Metal `aligned_merge_*`, WGSL `aligned_main`) take the base frame's sky mask and apply the CPU
  rule: where the mask is 255 and a neighbour's mask, sampled with that neighbour's warp tap, is under 255, the
  neighbour is a miss.
- `Config.starMergeExcludesWarpedGround` is now `horizonDetectionEnabled`, whichever merge runs. The composite uses
  the envelope of the warped horizons only with horizon detection off.
- Merges a GPU made before this are recorded `mergeExcludesWarpedGround = false` and are rebuilt. The merge algorithm
  version stays 3, so CPU-made merges are kept.

## Trade-off

The composite mask (`ia_star_sky_mask`) warps on the CPU. The GPU kernels' warp differs from OpenCV's at a small
fraction of fractional positions, so a pixel on the edge of a warped ridge can be counted differently by the two.
