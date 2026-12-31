# 4330: merge sources are matched to the base frame's exposure

## Decision

- Each source of a star or earth median merge is scaled by one gain per channel before the merge.
  No user setting.
- The level of a source is the interquartile mean, on about 200k samples, of the sky (star merge)
  or the ground (earth merges) under the horizon mask. Without a mask the sky is the whole frame
  and there is no ground to match.
- The target is a Theil-Sen line through the log of the window's levels, read at the base frame, so
  the merge still smooths flicker.
- No gain at all when fewer than three sources are measured, or when in every channel the line, read
  at the window's median offset, is within 1% of its level at the base frame: that is where the
  unmatched median sits, and a window with as many sources after the base as before it has the base
  there, however the level moves. So gains are used only where a window is lopsided, as at the ends
  of a sequence. A channel whose target is under 1/256 of full scale is left alone. Gains are
  clamped to [2/3, 1.5].
- Gains on any movement of 1% across the window was tried first and applied to ordinary nights: a
  clear night (`a7sii_10`) drifts 0.5 to 0.8% a frame in blue, so every window got gains, and a
  marginal airplane pin was lost on Linux. A higher tolerance, a requirement that the drift be
  monotonic, and one that the channels agree were rejected: that night's drift is monotonic, and at
  dusk red rises while green falls.
- The gain is applied to source pixels on the CPU before warp and kernel, so the CPU, Metal and
  WGSL kernels are unchanged and see the same pixels. Resident and streaming merges are
  bit-identical. The cached decode is never written; a resident merge without warps scales a band
  of rows at a time rather than holding a second copy of every source.
- The horizon mask merge is not matched.
- `ArtifactInputs.mergeAlgorithmVersion` is 4 (2 brought the matching in, 3 is an unrelated merge
  change, 4 is the lopsided-window rule): existing star and earth merges, outliers and output are
  rebuilt once; the alignment is kept.
