# 1574: bridge wide fragments in the combined horizon

Context: a9-1 (p0-07_11_2026-a9-1) has p95_error_pct 5.558, columns_off_pct 14.7 after the
spike guard of decision 1569.

Stage that let the cloud edge through: the final guard (`suppressSpikes`), hypothesis (c) of
the plan. It clamps to median ± tolerance, so wide dashes survive. The base methods and
brush scoring (a, b) were not instrumented; the corpus eval could not be run in this
session, so no before/after beyond the nightly's 5.558 is recorded. Confirm with the next
nightly.

Decision: add `bridgeFragments` (wide median, runs < half window replaced by the median).
Baseline and tolerances are untouched.
