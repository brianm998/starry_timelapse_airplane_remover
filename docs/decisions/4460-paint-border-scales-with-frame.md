# The removal paint border scales with the frame

`outlierGroupPaintBorderPixels` (8) and `outlierGroupPaintBorderInnerWallPixels` (2) are pixels at a
6000 px long side. The size applied is the stored value times the long side over 6000 (`FrameScale`,
decision 4385), unrounded. The stored settings and their defaults are unchanged.

The output stage's input record holds the applied values, so finished frames are rebuilt only where
the applied size differs from what they were painted with.

Consequences:

- A sequence that is not 6000 px on its long side renders its output once more, also an automatic one
  that paints no border.
- A crop scales by its own long side although its pixel scale is unchanged.
- Trail width may follow the lens more than the pixel count. A user can raise the stored values.
