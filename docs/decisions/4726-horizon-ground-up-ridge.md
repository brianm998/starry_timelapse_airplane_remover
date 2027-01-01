# 4726 — a ground-up ridge estimate for per-frame horizons over black ground

Task #4987.

## Decision

The unguided per-frame detection (`Params.chainStairSteps` on, no prior) also reads the horizon from the ground up
(`HorizonGroundRidge`): in each column, the first rise above the ground's level that lasts 5 rows at working size.
Where the combined seed is more than a seed band above that line, or missing, the Random Walker is seeded from the
ridge instead, and the walker's answer is then held on or below the ridge, since it climbs from a dim ridge into the
glow above it. A seed is never moved up, and nothing moves unless at least a tenth of the columns are that far above.

The estimate declines unless all of these hold:

- every sixteenth of the bottom 2% of the frame is no brighter than 3% of full scale;
- at least 80% of columns rise above the ground (6 noise deviations, at least 0.2% of full scale) above that strip;
- the line across columns is continuous: at most 5% of columns more than 2% of the height off its median, and no step
  over 4% of the height;
- the median ridge is in the lower 40% of the frame.

The temporal detector's guess and the guided (prior) path are unchanged, so `TemporalHorizonDetector.algorithmVersion`
stays as it is. `movingHorizonDetectionAlgorithmVersion` stays 2, as in decision 4601.

## Why

On p0-08_15_2026-a7riii-1-aurora every base method sat on cloud edges a fifth of the height above a dim ridge. The
ground there is clipped to exactly 0, so the ridge is unmistakable from below, and task #4859 found that no rule
applied after the combine could reach it. Lit ground, snow and water reflections give no such reference, so there
the estimate says nothing.

## Rejected

- Another post-processing rule on the combined line: the seed has nothing near the ridge to work from.
- Making the estimate one more weighted method in the combine: the five edge methods agree on the clouds and would
  outvote it.
