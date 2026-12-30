# 4457 — horizon edge-ledge repair

The flat-run repair needs a stretch 4% of the height above its neighbours. A ledge at an image edge can be lower, so
`repairEdgeLedges` handles the edges separately, with tighter evidence. Per-frame path only (`chainStairSteps`):
the temporal guess is unchanged (decision 1604). All fractions are of the image height unless said.

A stretch from an edge is replaced by a flat continuation of the line past it when:

- it is `width/40` to `width/4` wide and its range is at most 2.8% (`quietRunRangeFraction`);
- it ends in a step down of at least 1.3%;
- the median of the next `width/40` columns (the inner line) is 2.5-8% below the stretch's median;
- those columns vary by at most 1.2%;
- `width/20` further inward the line is at most 1% lower than the inner median.

Of several qualifying steps the innermost wins (a9-1's right edge has a smaller step inside the real one).

Why each bound, measured on the dev split:

- Over 8% is a real object at the edge.
- Without the 1.2% test, the noisy a7riiia frames and a7riii LRT_00250 were flattened off correct terrain.
- Without the slope test, a ridge rising to the edge (a9-1 2025-03-01) was flattened.
- A 1.8% step (with 3% minimum height and no slope test) left most of the 2024-11-30 ledges in place, and a
  segment range of 2.2% left several too.
- Lowering `flatRunHeightFraction` or widening the seed band was rejected: both act on the whole width.

The thresholds are tuned on few samples; the holdout split, not used for tuning, improved as well.
