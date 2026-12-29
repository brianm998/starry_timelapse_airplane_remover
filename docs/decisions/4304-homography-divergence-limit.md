# 4304: how far a neighbor warp may move

The limit on a warp's deviation per frame of distance is 20 px at 6000 x 4000, multiplied by the frame's diagonal over the
6000 x 4000 diagonal (31.7 px at 9504 x 6336). With no frame size it is 20.

A static sequence with no warp within the limit uses the sets whose warps failed on magnitude alone, if they agree: each set's
shift (median translation per frame, as a vector) lies within 8% of the median shift, and the agreeing sets are at least two
and more than half of the eligible ones. Otherwise the run aborts as before. Vectors, so that equally long shifts in different
directions do not agree; a majority, because the median of scattered fits is always near at least one of them.

Trade-off: the limit is also tighter than before on frames under 24 MP (12 px at 3840 x 2160, 6 px at 1920 x 1080). A static
sequence over it is still accepted by the agreement rule. A moving-camera frame over it is not a donor for gap filling and is
repaired from one that is, or keeps its measured set when there is none.
