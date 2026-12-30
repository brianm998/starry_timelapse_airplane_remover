# 4444 — Outlier modes finish from the saved aligned reference

Task #4557.

## Decision

Selective and automatic-with-outliers runs save the blended star and earth reference that the outlier
subtraction builds, as `<temp>/aligned-reference/<frame>/<horizon digest>.tif` (uncompressed 16-bit),
and finish the frame from it. In those modes the two full-size aligned TIFFs are no longer written.

- No client view needs the full-size aligned files: both build one on demand
  (`ensureFullSizeAlignedImage`), as in the default mode.
- The file is named after a digest of the final horizon mask, so a changed mask (painted reference,
  recomputed merge) finds nothing. It is deleted with the aligned or subtraction images, which covers
  homography and merge-setting changes.
- It is not a `FrameViewMode`: no client shows it.

## Where the two builds are not the same image

`loadOrCreateAlignedReference` (subtraction) and the finish differ in two cases. No reference is
saved there and nothing changes (`Config.keepsAlignedReference`):

- **8-bit sources.** `finishSelective` converts both aligned images to 16 bits and then blends; the
  subtraction blends at 8 bits.
- **Horizon detection on, earth alignment off.** `createAutoProcessedImage` takes the ground from the
  original frame; the subtraction takes it from the earth merge.

## Trade-off

An aligned view of a finished outlier frame, or a re-finish after the reference has gone stale, now
merges the neighbours again instead of reading files.
