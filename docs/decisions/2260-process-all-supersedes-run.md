# 2260 — Process All during a run supersedes it

Decision: `beginProcessing` records whether a run is in flight, counts a drain in `drainsInProgress`, and in its task
(after an earlier Stop's cancel) awaits `cancelAllOperationsAndWait()`, then rebalances `drainsInProgress` and calls
`applyPauseToBuilder()`. The drain runs even when there is nothing to build. The menu items stay enabled.

Why: `FrameGraphBuilder.build` surveys the disk and knows nothing of queued operations, so an overlapping build duplicates
every queued-but-unwritten step. Desktop's daemon already stops the old run first.
