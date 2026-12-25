# 3508: A run releases a frame's outlier groups once no merge needs them

Decision: StarCore releases on the completion path (`MergeOp` and `OutlierOp` `willFinish`) through
`releaseOutlierGroups()`, which writes decisions first and refuses while the frame has an unsaved edit
or a save under way, a merge of it or a neighbour is pending, or a client holds it. All three front ends
get this without code of their own.

A client says which frames it is showing with `setHoldsOutlierGroups(_:)`; the mac gui sets it for its
outlier window plus one and the grid selection. The daemon holds nothing yet, so its frame info reports
the counts kept at release (`releasedOutlierCounts()`).

A release writes the classifier's decisions only as a finish would (3706).
