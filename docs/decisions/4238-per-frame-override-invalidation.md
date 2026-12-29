# 4238: a per-frame override invalidates only the frames it reaches

`artifact_inputs.json` records each override map whole. `differences` no longer reports a map that both records hold and both
parse; `changedOverrideFrames` compares it frame by frame. A missing or unreadable map still makes the whole stage stale.

What a changed frame reaches:

- Clean method: that frame's output.
- Static neighbour count: that frame's aligned merge, outliers and output.
- Aligned neighbour count, fixed camera or horizon detection off: that frame's alignment and what follows. A fixed camera's
  merged horizon is one vote over the whole sequence, so the count does not change it.
- Aligned neighbour count, moving camera with horizon detection: that frame's merged horizon and keypoints, plus the alignment
  and what follows of that frame and of every frame that aligns against it (their homographies were fitted to the old
  keypoints).

Trade-off: horizon consensus lines are rebuilt for the re-aligned frames only, although a line also draws on the detections and
ground fits of frames around it. Other frames keep theirs.

`staleStages` therefore says nothing about overrides, so the settings-change previews in both clients no longer warn about an
override made outside the settings sheet.
