# 4303: trail classifier feature values change before the refit (#4551)

## Features whose values changed
The training tables must be written again before the next refit; rows computed before this change do not match.

- `neighborLineThetaScore`, `neighborLineRhoScore`, `neighborLineSizeScore`, `neighborLineBrightnessScore`,
  `neighborLineDistanceScore`: both ends of a trail are searched (only one was), the first and last frames
  are scored against their one neighbour (they were zero), and thin groups now have two ends to search from.
- `pixelBorderAmount`: counts side neighbours, not only diagonal ones.
- `maxHoughTransformCount`: 0 when the best line is one of the made-up corner diagonals (it was 66 or 68 votes
  over the group size).

`BoundingBox.intersections` also serves `edgeDistance` and the matrix blob connector. Lines along a top or left
edge, or through a corner, are now found.

## Shipped forests
The 2025-07 forests were trained on the old values, so some decisions change until the refit ships. No feature
version keeps the old values: see the pin check in the task's submission notes. No pin was moved.
