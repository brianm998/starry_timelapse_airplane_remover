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
version keeps the old values, because every removal pin that held before still held. No pin was moved.

Pin check (CPU merge, legacy forests, `gherkin/measure-classifier.sh`, since `measure-removal.sh` only reports and
does not evaluate pins). The datasets were rebuilt from `test_data`, so they may differ from the released archives.

| case | pins checked / failed, before and after | pass fraction before | after |
|---|---|---|---|
| selective 16-bit airplanes | 37 / 0 | 0.212 | 0.279 |
| auto JPEG airplanes | 37 / 0 | 0.850 | 0.907 |
| auto 16-bit airplanes | 37 / 0 | 0.845 | 0.912 |

Selective 16-bit unchanged-outside pixels (limit 25000): 4952 before, 6997 after. The table-model arm was not
measured, since no models ship.
