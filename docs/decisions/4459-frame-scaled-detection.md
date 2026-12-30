# 4459 — blob detection's pixel values are for a 6000 pixel frame

- Every length and pixel count in the blob steps, and `smallTrashMax`, is in pixels of a frame 6000 on the
  long side. `FrameScale.factor` (long side / 6000) turns it into the frame's own: lengths × factor, pixel
  counts × factor². At 6000 nothing changes. Below it, no positive value drops under 1.
- Scaling happens only when a frame runs (`AbstractBlobProcessor.process`). Presets, the user's
  `~/.star_custom_processor_steps.json`, the daemon and both Blob Processing windows keep reference values.
  A value the user typed is read the same way, so a custom copy of a preset behaves like that preset; the
  windows say so.
- `minLineScore` scales as a length: it is a sum over the pixels near a line, which grows with the trail.
- Not scaled: intensities, contrast and overlap percentages, counts of lines, blobs and iterations, the
  insides of the Hough/KHT transforms, `ignoreLowerPixels` and the paint border.
- A cropped frame is scaled by its own long side, not by the camera's.
- `ArtifactInputs.outlierAlgorithmVersion` is 2, so every sequence's outliers are rebuilt once, 6000 pixel
  ones too.
