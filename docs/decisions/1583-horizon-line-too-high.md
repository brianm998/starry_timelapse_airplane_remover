# 1583: horizon line too high (a7riii aurora, a7sii-1, a9-3)

Context: nightly cluster `exact/line-too-high/untagged` at 3ba3c9e57 (dev split, mean_error_pct):
aurora per-frame 22.454, a7sii-1 temporal 3.830 / per-frame 2.890, a9-3 per-frame 1.721.

Causes found (instrumented a7sii on the median image, base methods dumped per column):
1. Aurora per-frame: point stars gave every base method a "ground" of its own, in the star field at ~12%.
2. a7sii: the *combined* line was right (856-880 at the right edge, truth ~870) but the Random Walker,
   seeded on it, wandered up onto a cloud edge 100-250px higher over 20% of the width. The temporal
   refiner then followed the bad guess to the top of its 12% corridor (630 vs truth ~870).
   Run-voting could not catch it: the wrong stretch is wider than a dash and self-consistent.

Decisions (all in `CombinedHorizonDetector`):
- `withoutPointStars`: grayscale opening (radius 2 at working size, per channel) of the 512px image the
  base methods see; the Random Walker still sees the original. Aurora 22.454 -> 5.097 alone.
- `boundedBySeed`: the Random Walker's line is clamped to seed +/- 3% of height before the spike guard.
  a7sii per-frame 2.89 -> 2.663, temporal 3.83 -> 1.339; aurora 4.984; a9-3 1.721 -> 1.113.
- `bridgeFragments` second tier: against a width/3 median, runs off by 6% of height and under ~width/9
  are bridged (the 2% tier is untouched: 4% on it removed real ground texture, see 1574).

Numbers (horizon_corpus/gate.sh, CPU merge): dev aggregates mean_error_pct moving 0.771 -> 0.537,
stationary per-frame 10.92 -> 2.574, temporal 1.325 -> 0.495. Holdout per-frame 0.563 -> 0.510,
temporal 0.2682 -> 0.2683 (inside tolerance). Only dev sample worse: a9-1 2025 0.264 -> 0.305 (sample
tolerance 0.5). Baseline rewritten with `baseline.py make`; tolerances untouched.

Not done: the a9-3 water-reflection line and the aurora's remaining ~5% (the line follows dark cloud
over a bright glow in the worst frames); the row-profile guard from the plan was not needed.
