# 1720: score the matrix Hough connector's lines on brightness (#1969)

**Cause.** `process(_:)` split `analyzer.pixelatedImage` (blob ids) once and used it both as the line finder's input and as the id
lookup, so `HoughLineFinder.intensityScore` weighted arbitrary id magnitudes. Invisible on develop (0 tiles at `overlapPercent: 20`);
with #507's tiling live, lines joined unrelated blobs (a7sii_10 automatic 191/226 -> 172/226, 17 of 42 pins lost).

**Decision.** `BlobAnalyzer.brightnessImage()` builds, on demand, a 16 bit image of each blob pixel's `uInt16Value` (clamped to >= 1 so
`sortablePixels` keeps it). The connector splits it and the id image with identical arguments; brightness tiles feed the finder, id
tiles feed the lookup; differing tile counts skip the frame with a warning. `pixelatedImage` is unchanged (LinearBlobExtender uses it).

**Verification.** New `HoughMatrixBrightnessImageTests`. The exit script runs them. The test target was compiled locally with
`swift build --build-tests` (the first two test rounds were red because the test put `await` inside XCTest autoclosures and never
compiled); MASON bound no test suite at the develop step, so the tests themselves first run in the test step.

**Not verified.** A2, the removal pins with the tiling fix applied, needs a release cli run of a7sii_10 and the removal features; it
was not run here, so whether the pins hold is unknown. Do not read this change as proof that #507 is safe to land: run A2 first.
