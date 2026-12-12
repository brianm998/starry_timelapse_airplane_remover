# 2221: the disk estimate adds a pixel-sized term for the lossless intermediates

## Problem
`DiskSpaceCheck` sized a run as 4× the input files. Since decision 0872 the full-size intermediates are TIFFs whatever the input
format, so a JPEG sequence (12 MP: ~2.4 MB as JPEG, ~72 MB as 16-bit RGB TIFF) passed the check and then filled the disk. A
volume reporting 0 bytes free was treated as "unknown" and never warned about.

## Decision
`estimatedPeakBytes = max(input × 4.0, input × outputToInputRatio + frames × width × height × intermediateBytesPerPixel)`,
with the old estimate when any dimension is unknown. `availableBytes` returns 0 (not nil) when free is 0 but total capacity is
known. The cli passes the first frame's size; both clients' location sheets pass the frame count and pixel size (probe for a
video, first image header for a sequence). The constants and cases are shared through `gherkin/ui/vectors/constants.json`.

## Measurement
a7sii_10 (19 JPEG frames, 4240×2832, 45,436 KB), release cli, `--keep-temp-files`, 2026-12-11. Selective: temp 1,398,216 KB
(6.28 bytes/pixel), output 40,128 KB. Automatic: temp 50,452 KB, output 36,760 KB. `intermediateBytesPerPixel` = 6.3.
`outputToInputRatio` stays 1.14 (the older, larger figure; re-measured 0.81-0.88).
