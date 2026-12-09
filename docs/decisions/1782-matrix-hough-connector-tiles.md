# 1782 — The matrix Hough connector gets tiles again

Task #140. The four presets pass `overlapPercent: 20`; `mat_wrapper_split` computes
`step = tile * (1 - overlap)`, so 20 gave a negative step and zero tiles, and the step mapped nothing
since the C++ port.

Decision: `Args.overlapFraction` treats values above 1 as percentages (20 becomes 0.2) and leaves
fractions alone; both splits in `process()` go through `tiles(of:args:)`. The presets now say 0.2;
saved steps holding 20 work too. The Codable key is unchanged. C++ untouched. Scoring is as left by #1969.

Tests: `HoughMatrixTilingTests` (9 tiles for 400x300 at 200x150, 20 or 0.2; normaliser; two collinear
blobs joined across tiles); the old "nothing changes" test now expects the pair to join.

## A/B on test_a7sii_10 (A2, A4)

NOT MEASURED in this change. The task's session could not run `swift test` or `measure-removal.sh`
(run_check selected no suite for the change, and builds are not allowed in the shell), so there are no
before/after removed-object or collateral numbers and the 42 pins are unconfirmed. Nothing was retuned.
The removal Gherkin features on CI are the check; if they go red, stop and report (A4).

Reverted by #2122, see 1921-gherkin-removal-red-tiling-reverted.md.
