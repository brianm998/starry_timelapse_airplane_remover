# 4400 — When the sequence's focal length is forced on a frame

Decision: a frame whose ground could not calibrate a focal length is refitted at the median of the calibrated
frames only if there are at least 5 of them, at least 80% are within 5% of the median, and the nearest
calibrated frame before and after it are within 5% too. Calibrated frames are never changed.

Why: the focal length belongs to the lens, but a zoom moved during the shoot must not be forced to one value.
The overall spread catches a zoom that splits the sequence, the neighbour test a short zoomed stretch. A 5%
error in f costs well under a pixel at the edges of a +-4 neighbour (ImageAligner.cpp,
calibrateGroundFocalLength), and the spread measured on real footage is far inside it (docs/stages/s4647.md).

The row keeps `groundFocal.refit`, so a resumed run does not fit it again unless the median moves by more than
0.5%.
