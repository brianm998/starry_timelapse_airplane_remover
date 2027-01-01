# 4601 — a per-frame Random Walker that climbed out of its seed's band

Task #4859.

## Decision

In the unguided per-frame detection (`Params.chainStairSteps` on, no prior), `boundedBySeed` differs in two ways:

- A column where the walker climbed more than 3/8 of a band past the band's upper edge (`climbedWalkerSlack`) goes to
  a quarter band above the band's centre (`climbedWalkerLift`). Nearer the band, and below it, it is clamped to the
  edge as before.
- On a stretch of seed within 1px over at least a fifth of the width, a walker more than 2.5 bands from the seed is
  kept as it is, unless such stretches cover more than half the width (a flat horizon).

The temporal detector's guess and the guided (prior) path are unchanged, so `TemporalHorizonDetector.algorithmVersion`
stays 4. `movingHorizonDetectionAlgorithmVersion` stays 2: a bump rebuilds whole moving sequences, and this is a
repair of the same kind as the earlier spike repairs, which did not bump it.

## Why

- On the a7riii and a9-3 samples the walker climbed onto haze, and the clamp left a flat ledge 3% of the height (the
  band) above the ridge.
- On p0-09_16_2023-a7sii-1 the seed was DP's line pinned dead flat about 9% of the height below the ridge, and the
  clamp threw away the walker's correct answer.

## Rejected

- Moving every climbed column to the band's centre: much better on the four samples that failed, but where the seed
  sits below the ridge it calls ground sky. `ground_leak_pct` on the approximate dev samples went from 0.91 to 1.09,
  past the corpus gate's 0.2 tolerance over its 0.80 baseline.
- Moving every climbed column to 3/8 of a band above the centre: inside the tolerance on dev (0.96), but the gate's
  holdout aggregate for the moving approximate category was red (0.46 against 0.23 + 0.2). The setting kept was
  chosen on dev for its smaller leak (0.93) and then checked once against the gate (0.38).
- Taking the seed on both sides of the band: a little better on a9-3, worse on the aurora.
- Choosing another brush radius, or the median of the three: worse on the aurora or on a9-3 and a7riii.
- Believing the walker over any long flat stretch of seed: on a truly flat horizon (the painted-band test) a
  stray walker then won over a correct seed.
- Widening `repairEdgeLedges`: not needed, the ledge came from the clamp.

The thresholds were chosen on the dev split.
