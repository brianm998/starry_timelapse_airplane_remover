# 1921: Gherkin removal red on develop; matrix Hough tiling reverted (#2122)

## Cause
#1782 (commit e399ac192) made the matrix Hough connector's tiling live: the presets passed
`overlapPercent: 20` but `mat_wrapper_split` reads a fraction, so the split had always yielded no tiles
and the connector did nothing. After #1782 it produced tiles and joined unrelated blobs, and the
classifier then decided airplane trails "keep". The record for #1782 said nothing was measured and to stop
if the removal Gherkin features went red. The earlier attempt (1720) saw 191/226 fall to 172/226 with 17 of
42 pins lost for the same reason.

## Evidence
Run 48141926189 (commit 19b5cec69): a7sii_10 automatic jpeg 176/226 passed, 23 pins failed
(passFraction 0.779); tiff16 selective 16/240; earlier green runs had 188/226 and 42/42 pins.
Failures were trails whose only touching group was decided keep.

## Change
Reverted #1782: the connector gets no tiles again (presets `overlapPercent: 20`, no `overlapFraction`,
no `tiles(of:args:)`, HoughMatrixTilingTests removed). #1720's brightnessImage scoring fix is kept.
Thresholds and pins untouched; C++ untouched.

## Follow-up
Re-land tiling only after a release cli measurement of a7sii_10 (automatic and selective) with
`gherkin/measure-removal.sh`, holding pins at 42/42.
