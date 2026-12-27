# A corrected homography row keeps the measurement

Validation replaces the set in a frame's `homography.db` row. A moving pass now also stores the measured set in the
same JSON blob (`measuredNeighborHomography`, empty when there was no stored set to measure), and always computes from
it. Substituted warps are `.usedExistingHomography`. One blob keeps the schema, deletes and fresh writes as they were.

A row without the field counts as measured. That includes substitutes written by older versions, which cannot be told
apart; recomputing the alignment clears them. Static validation computes as before.

A pass's rows are written in one transaction before the operation returns. A frame whose matrices changed has its
cached aligned (and, for the sky, subtraction) images deleted so that they are rebuilt.
