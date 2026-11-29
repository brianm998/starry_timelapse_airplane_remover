# 1397 — corpus-eval scores star's own detection, a sample at a time

`horizon_test_bench corpus-eval` calls the code that ships: the unguided per-frame path is now
`CombinedHorizonDetector.detectAtWorkingSize` (moved out of `FrameHorizonProcessor`, which calls it),
and the stationary path is `TemporalHorizonDetector`'s median and line. Guided-by-reference
detection is left out because the corpus mask would be its own reference.

A sample's score on a path is the mean over its frames, and a category (`kind/path/precision`) or tag
aggregate is the mean over samples, so a 48 frame sequence weighs the same as a 3 frame one.
Alternative rejected: a mean over frames, which long stationary sequences would dominate.

A manifest sample with no precision is scored with the exact metrics under its own `unreviewed`
category, so it is evaluated but never mixed into exact or approximate numbers. Any other value, an
unreadable file or a failed detection fails the run. Holdout output is aggregates only, and `--only`
refuses a holdout sample, whose aggregate would be its own row.

A holdout category or tag with a single sample still shows that sample's numbers as an aggregate;
the split has to be large enough for that not to matter.

`results.json` takes `star_sha` from the HEAD of the checkout the tool was built from at run time
(`-dirty` when tracked files differ), so rebuild after changing commits.
