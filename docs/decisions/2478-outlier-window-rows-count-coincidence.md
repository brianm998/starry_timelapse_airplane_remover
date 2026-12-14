# 2478: the outlier window feature does not compare the two frames' counts

Task #2740. `uiOutlierWindowRows` asserted that frame 1's `outlier.window.count` differs from frame 0's. On macos-15 CI
the cli run gave 16 large groups for both frames, so the step timed out although the window followed the frame (title
"Outliers for frame 1", 17 blobs loaded for it). The counts come from each runner's own cli run, so they can coincide.

Decision: the feature drops the noted-count comparison and asserts only that both frames' counts are loaded (not
"Information about 0 outlier groups") plus the title. The per-frame refill is pinned by unit tests
(`OutlierWindowRowsTest` on desktop via `outlierWindowGroupIds`, `OutlierWindowTests` on the gui).
The step definitions stay: `uiOutlierClicks` and `uiOutlierMultiClick` still use them. See 1747.
