# 4463 — the GPU star merge ignores warped ground too

Task #4732. Follows 4394.

## Decision

- The Metal and WGSL fused aligned-merge kernels take the ground mask and apply the CPU merge's rule: where the base
  frame is sky and a neighbour's warp reaches the pixel, the neighbour is a sample only if the mask sampled by that same
  warp is 255.
- `Config.starMergeExcludesWarpedGround` is horizon detection alone; the GPU setting no longer matters. The stored
  merge input keeps its name, so merges made by a GPU run with the old envelope are rebuilt. The merge algorithm version
  does not change.
- The composite mask is still computed with the CPU warp, whichever merge ran. A GPU and a CPU warp can round a boundary
  pixel differently, so the two can disagree there by a pixel.

## Why

The GPU merge should keep the same stars as the CPU one. Computing the composite mask a second way for the GPU would not
be worth it for single boundary pixels under the composite's feather.
