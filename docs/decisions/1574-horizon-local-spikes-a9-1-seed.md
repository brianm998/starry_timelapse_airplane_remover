# 1574: bridge wide fragments in the combined horizon

Context: a9-1 (p0-07_11_2026-a9-1) had p95_error_pct 5.558, columns_off_pct 14.7 after the
spike guard of decision 1569 (nightly at fd6e4594).

Stage that let the cloud edge through: the final guard (`CombinedHorizonDetector.suppressSpikes`),
cause (c) of the plan. It clamps each column to median ± 2% of height with a width/16 window,
so a 30-60 column dash either moves its own median or is left at median ± 2%, and the dashes
survive. The base methods and brush scoring (causes a and b) were not instrumented; the
measured improvement from fixing the guard alone is the evidence that it is the stage.

Decision: add `bridgeFragments` after the clamp: against a width/6 running median, a run of
columns off by 2% of height or more (`>=`, so dashes the clamp left at exactly median ± 2% are
included) and narrower than half that window is set to the median. Wider runs (real cliffs)
and nil columns are kept. Baseline and tolerances are untouched.

Numbers (horizon_corpus/gate.sh, reduced input, CPU merge):
- a9-1 p95_error_pct 5.558 -> 5.214, columns_off_pct 14.73 -> 14.36, mean_error_pct 0.993 -> 0.969.
- Holdout: band-guided p95 0.328, per-frame 2.063, temporal 2.296, all within baseline tolerances.
- Rejected settings: 1% tolerance flattened real ground texture (holdout band-guided p95
  0.33 -> 1.27, gate red); 4% left a9-1 at 5.558.
