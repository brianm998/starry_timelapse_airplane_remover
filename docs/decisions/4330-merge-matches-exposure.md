# 4330: merge sources are matched to the base frame's exposure

## Decision

- Each source of a star or earth median merge is scaled by one gain per channel before the merge.
  No user setting.
- The level of a source is the interquartile mean, on about 200k samples, of the sky (star merge)
  or the ground (earth merges) under the horizon mask. Without a mask the sky is the whole frame
  and there is no ground to match.
- The target is a Theil-Sen line through the log of the window's levels, read at the base frame, so
  the merge still smooths flicker.
- No gain at all when fewer than three sources are measured or every channel's line stays within 1%
  over the window. A channel whose target is under 1/256 of full scale is left alone. Gains are
  clamped to [2/3, 1.5].
- The gain is applied to source pixels on the CPU before warp and kernel, so the CPU, Metal and
  WGSL kernels are unchanged and see the same pixels. Resident and streaming merges are
  bit-identical. The cached decode is never written; a resident merge without warps scales a band
  of rows at a time rather than holding a second copy of every source.
- The horizon mask merge is not matched.
- `ArtifactInputs.mergeAlgorithmVersion` is 2: existing star and earth merges, outliers and output
  are rebuilt once; the alignment is kept.
