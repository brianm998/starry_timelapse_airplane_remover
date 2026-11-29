# Horizon band fit vs sky tracking: benchmark (task #1369)

Question: does `pib_sky_tracking_horizon` beat the painter's current band fit
(`FrameHorizonProcessor.computeCombinedHorizonInBand`) on every painted horizon we have?

Result: no. Sky tracking is far better on the one clean dusk frame and on two night sequences
(a9-3, a9-1 2026-07-11), roughly even or worse on the rest, and clearly worse once the band is wide
(±400, or a straight band). The verdict line and the groups that lost are at the end.

## How it was run

- Tool: `horizon_test_bench band-fit horizon_test_bench/band-fit-manifest.tsv --csv plans/horizon-band-fit-benchmark.csv`
  (release build, `STAR_USE_GPU_FOR_MERGE=0`, through `pipeline/bin/starpipe heavy --`, one process, pairs in sequence so
  at most one large TIFF is decoded at a time on any volume). Raw numbers for every (pair, band, method):
  `plans/horizon-band-fit-benchmark.csv`. Tables below are made from it by `horizon_test_bench/band_fit_report.py`.
- Current band fit: **reproduced**, not called (calling it needs a whole `FrameHorizonProcessor` and image accessor).
  `BandFit.currentBandFit` follows it step for step with view size = image size: SIOX band fractions from the band's
  global min/max ∓/± 0.02, `CombinedHorizonDetector.detect`, per-column row from the mask, clamp each column into
  [top, bottom], nearest-neighbour fill of leading/trailing nil columns. `knownSkyFloor`/`knownGroundCeiling` are absent
  (no brush strokes), which makes them equal to the band, as in the original.
- Sky tracking: `PixelatedImageBridge.skyTrackingHorizonWithFound` with `pib_sky_tracking_default_params()`, original frame as is.
- Reference line per column: first row at or below 127 in the painted mask (sky white), via `asHorizonMask`. Columns with no
  ground are skipped in the error. Errors count columns where both the reference and the method have a value.
- Bands, from the reference line: `follow±R` = 1200-px moving average of the reference, ± R, R in 150, 250, 400;
  `straight±R` = median reference row ± R, R in 250, 400. R is scaled by image height / 5304 (the 1200-px window is not scaled).
- Timing: seconds per frame, release build; current band fit about 2.1 s (dominated by `CombinedHorizonDetector.detect`),
  sky tracking 0.11 to 0.19 s. A debug build of the bench is about 20x slower for the current fit.

## How originals were matched to references

Each `star_temp_*` directory's `config.json` gives `imageSequencePath` and `imageSequenceDirname`; the sequence's original
frames are in `<imageSequencePath>/<imageSequenceDirname>/`. The per-frame reference in `horizonReference/` has the same
file stem as the run's frame (`image_0170.tiff`, `LRT_00165.tiff`), possibly a different extension (`.tif`/`.jpg`), so the pair is
the original in that directory with the same stem. Every pair has exactly one candidate, and the original and the reference have
identical pixel dimensions in all 63 pairs (checked with `sips`). A lone `reference.tiff` is skipped as an auto median.
The DEMO_PREP original is in the sibling directory without the `star_temp_` prefix. `star_temp_earth672*` and `star_temp_STARS*` were skipped.
The manifest is `horizon_test_bench/band-fit-manifest.tsv` (63 pairs: DEMO_PREP 1, a9-2-aurora-topaz 12, a9-2 13,
a9-1-2025 12, a9-3 10, a9-1-2026-07 9, FIXED a9-1 3, a7riii-1 aurora 1, fx3-1 1, a7sii-1 1).
The report's last table lists every pair.

## Results

Values are means over the frames of each group.

### Per sequence group: mean |error| px (mean over frames) — current / skytracking / ratio

| group | frames | follow±150 | follow±250 | follow±400 | straight±250 | straight±400 |
|---|---|---|---|---|---|---|
| DEMO_PREP-a7riii-2 | 1 | 62.5 / 1.8 / 0.03 | 73.3 / 1.8 / 0.02 | 80.3 / 1.8 / 0.02 | 94.5 / 1.8 / 0.02 | 96.2 / 1.8 / 0.02 |
| a9-2-aurora-topaz-2024-03-16 | 12 | 21.9 / 7.6 / 0.35 | 23.2 / 23.6 / 1.01 | 25.5 / 62.4 / 2.45 | 24.9 / 35.5 / 1.43 | 24.9 / 66.7 / 2.68 |
| a9-2-2024-03-16 | 13 | 19.2 / 4.8 / 0.25 | 19.2 / 9.3 / 0.49 | 19.2 / 26.6 / 1.39 | 21.9 / 20.1 / 0.92 | 19.1 / 27.8 / 1.45 |
| a9-1-2025-03-01 | 12 | 13.9 / 14.5 / 1.04 | 17.0 / 27.7 / 1.63 | 21.1 / 61.6 / 2.92 | 37.9 / 103.1 / 2.72 | 29.8 / 109.7 / 3.68 |
| a9-3-2026-05-16 | 10 | 51.9 / 19.3 / 0.37 | 59.0 / 32.5 / 0.55 | 82.8 / 56.3 / 0.68 | 74.3 / 48.6 / 0.65 | 76.2 / 60.5 / 0.79 |
| a9-1-2026-07-11 | 9 | 22.7 / 2.6 / 0.12 | 27.5 / 4.0 / 0.15 | 30.5 / 7.7 / 0.25 | 42.0 / 38.4 / 0.91 | 39.3 / 24.1 / 0.61 |
| a9-1-fixed-2026-10-17 | 3 | 0.9 / 4.2 / 4.84 | 0.0 / 4.2 / 2498.00 | 0.6 / 4.2 / 7.53 | 0.0 / 4.2 / 2498.20 | 0.0 / 4.2 / 3126.50 |
| a7riii-1-aurora-2026-08-15 | 1 | 2.0 / 5.5 / 2.73 | 2.6 / 7.4 / 2.84 | 3.1 / 127.7 / 41.72 | 2.5 / 9.0 / 3.64 | 2.5 / 57.7 / 23.00 |
| fx3-1-2026-10-17 | 1 | 0.6 / 2.3 / 4.16 | 0.6 / 2.3 / 4.16 | 0.6 / 10.8 / 19.47 | 0.6 / 4.0 / 7.23 | 0.6 / 10.3 / 18.64 |
| a7sii-1-2023-09-16 | 1 | 18.9 / 41.3 / 2.19 | 26.4 / 37.8 / 1.43 | 18.3 / 37.8 / 2.06 | 26.3 / 103.7 / 3.94 | 12.2 / 83.3 / 6.81 |

### Overall (all frames pooled): current vs skytracking

| band | method | mean px | mean % height | p95 px | >10px % | >25px % | max px | s/frame |
|---|---|---|---|---|---|---|---|---|
| follow±150 | current | 23.63 | 0.588 | 83.1 | 32.35 | 28.35 | 206 | 2.18 |
| follow±150 | skytracking | 9.65 | 0.248 | 43.3 | 15.00 | 10.01 | 220 | 0.11 |
| follow±250 | current | 26.53 | 0.660 | 94.1 | 30.71 | 26.84 | 292 | 2.12 |
| follow±250 | skytracking | 18.40 | 0.466 | 75.5 | 19.67 | 14.85 | 275 | 0.14 |
| follow±400 | current | 31.98 | 0.794 | 111.0 | 32.23 | 28.34 | 364 | 2.13 |
| follow±400 | skytracking | 42.16 | 1.049 | 136.0 | 27.09 | 22.61 | 395 | 0.19 |
| straight±250 | current | 36.24 | 0.901 | 128.3 | 36.35 | 32.16 | 561 | 2.12 |
| straight±250 | skytracking | 45.84 | 1.163 | 206.5 | 26.10 | 21.51 | 1048 | 0.11 |
| straight±400 | current | 33.84 | 0.838 | 123.7 | 32.34 | 28.23 | 547 | 2.08 |
| straight±400 | skytracking | 54.98 | 1.384 | 217.7 | 27.98 | 23.58 | 1120 | 0.15 |

### Per group, per band, all metrics (means over frames)

| group | band | method | mean px | mean % | p95 | >10px % | >25px % | max | s |
|---|---|---|---|---|---|---|---|---|---|
| DEMO_PREP-a7riii-2 | follow±150 | current | 62.51 | 1.179 | 184.0 | 51.92 | 43.67 | 206 | 2.75 |
| DEMO_PREP-a7riii-2 | follow±150 | skytracking | 1.77 | 0.033 | 6.0 | 1.08 | 0.00 | 24 | 0.18 |
| DEMO_PREP-a7riii-2 | follow±250 | current | 73.34 | 1.383 | 273.0 | 46.48 | 38.53 | 292 | 2.33 |
| DEMO_PREP-a7riii-2 | follow±250 | skytracking | 1.77 | 0.033 | 6.0 | 1.08 | 0.00 | 24 | 0.24 |
| DEMO_PREP-a7riii-2 | follow±400 | current | 80.33 | 1.514 | 327.0 | 46.74 | 39.03 | 364 | 2.14 |
| DEMO_PREP-a7riii-2 | follow±400 | skytracking | 1.77 | 0.033 | 6.0 | 1.08 | 0.00 | 24 | 0.59 |
| DEMO_PREP-a7riii-2 | straight±250 | current | 94.45 | 1.781 | 329.0 | 58.85 | 49.33 | 352 | 2.17 |
| DEMO_PREP-a7riii-2 | straight±250 | skytracking | 1.77 | 0.033 | 6.0 | 1.08 | 0.00 | 24 | 0.18 |
| DEMO_PREP-a7riii-2 | straight±400 | current | 96.23 | 1.814 | 342.0 | 51.92 | 43.67 | 376 | 2.15 |
| DEMO_PREP-a7riii-2 | straight±400 | skytracking | 1.77 | 0.033 | 6.0 | 1.08 | 0.00 | 24 | 0.27 |
| a9-2-aurora-topaz-2024-03-16 | follow±150 | current | 21.87 | 0.547 | 81.5 | 40.34 | 32.83 | 147 | 2.41 |
| a9-2-aurora-topaz-2024-03-16 | follow±150 | skytracking | 7.62 | 0.191 | 33.0 | 10.57 | 7.66 | 149 | 0.12 |
| a9-2-aurora-topaz-2024-03-16 | follow±250 | current | 23.24 | 0.581 | 90.7 | 39.76 | 32.22 | 212 | 2.21 |
| a9-2-aurora-topaz-2024-03-16 | follow±250 | skytracking | 23.57 | 0.589 | 87.4 | 19.94 | 17.65 | 232 | 0.14 |
| a9-2-aurora-topaz-2024-03-16 | follow±400 | current | 25.50 | 0.637 | 100.0 | 41.22 | 33.48 | 325 | 2.28 |
| a9-2-aurora-topaz-2024-03-16 | follow±400 | skytracking | 62.39 | 1.560 | 141.3 | 29.38 | 27.71 | 350 | 0.16 |
| a9-2-aurora-topaz-2024-03-16 | straight±250 | current | 24.89 | 0.622 | 91.2 | 43.30 | 35.98 | 205 | 2.14 |
| a9-2-aurora-topaz-2024-03-16 | straight±250 | skytracking | 35.55 | 0.889 | 147.5 | 25.52 | 22.68 | 345 | 0.11 |
| a9-2-aurora-topaz-2024-03-16 | straight±400 | current | 24.89 | 0.622 | 91.2 | 41.83 | 34.21 | 267 | 2.10 |
| a9-2-aurora-topaz-2024-03-16 | straight±400 | skytracking | 66.69 | 1.667 | 182.8 | 30.34 | 28.38 | 560 | 0.15 |
| a9-2-2024-03-16 | follow±150 | current | 19.16 | 0.479 | 78.1 | 36.06 | 31.42 | 145 | 1.97 |
| a9-2-2024-03-16 | follow±150 | skytracking | 4.85 | 0.121 | 24.4 | 11.12 | 2.93 | 138 | 0.10 |
| a9-2-2024-03-16 | follow±250 | current | 19.15 | 0.479 | 78.5 | 35.86 | 31.13 | 145 | 1.95 |
| a9-2-2024-03-16 | follow±250 | skytracking | 9.35 | 0.234 | 50.7 | 14.17 | 6.01 | 242 | 0.14 |
| a9-2-2024-03-16 | follow±400 | current | 19.16 | 0.479 | 78.2 | 35.94 | 31.28 | 145 | 1.96 |
| a9-2-2024-03-16 | follow±400 | skytracking | 26.57 | 0.664 | 96.9 | 21.89 | 14.06 | 356 | 0.19 |
| a9-2-2024-03-16 | straight±250 | current | 21.85 | 0.546 | 87.9 | 39.60 | 33.77 | 197 | 1.95 |
| a9-2-2024-03-16 | straight±250 | skytracking | 20.09 | 0.502 | 104.2 | 19.96 | 12.33 | 355 | 0.11 |
| a9-2-2024-03-16 | straight±400 | current | 19.09 | 0.477 | 77.5 | 35.83 | 31.11 | 145 | 1.96 |
| a9-2-2024-03-16 | straight±400 | skytracking | 27.77 | 0.694 | 107.5 | 21.87 | 14.05 | 452 | 0.15 |
| a9-1-2025-03-01 | follow±150 | current | 13.92 | 0.348 | 70.5 | 17.61 | 14.70 | 170 | 2.22 |
| a9-1-2025-03-01 | follow±150 | skytracking | 14.47 | 0.362 | 76.2 | 18.76 | 15.25 | 220 | 0.13 |
| a9-1-2025-03-01 | follow±250 | current | 16.97 | 0.424 | 82.2 | 18.05 | 15.11 | 246 | 2.23 |
| a9-1-2025-03-01 | follow±250 | skytracking | 27.67 | 0.692 | 121.1 | 25.77 | 22.31 | 275 | 0.16 |
| a9-1-2025-03-01 | follow±400 | current | 21.08 | 0.527 | 99.1 | 18.23 | 15.49 | 359 | 2.23 |
| a9-1-2025-03-01 | follow±400 | skytracking | 61.56 | 1.539 | 246.4 | 36.66 | 33.49 | 395 | 0.22 |
| a9-1-2025-03-01 | straight±250 | current | 37.94 | 0.948 | 151.0 | 31.08 | 27.50 | 391 | 2.23 |
| a9-1-2025-03-01 | straight±250 | skytracking | 103.12 | 2.578 | 405.8 | 37.51 | 34.97 | 1048 | 0.11 |
| a9-1-2025-03-01 | straight±400 | current | 29.81 | 0.745 | 132.3 | 22.81 | 19.58 | 536 | 2.20 |
| a9-1-2025-03-01 | straight±400 | skytracking | 109.65 | 2.741 | 456.0 | 39.18 | 36.66 | 1120 | 0.16 |
| a9-3-2026-05-16 | follow±150 | current | 51.89 | 1.297 | 109.1 | 55.22 | 52.49 | 167 | 2.42 |
| a9-3-2026-05-16 | follow±150 | skytracking | 19.26 | 0.482 | 79.0 | 31.10 | 21.16 | 162 | 0.09 |
| a9-3-2026-05-16 | follow±250 | current | 59.01 | 1.475 | 130.9 | 48.83 | 45.60 | 283 | 2.36 |
| a9-3-2026-05-16 | follow±250 | skytracking | 32.51 | 0.813 | 116.9 | 36.34 | 26.67 | 215 | 0.14 |
| a9-3-2026-05-16 | follow±400 | current | 82.77 | 2.069 | 180.1 | 57.82 | 55.10 | 362 | 2.30 |
| a9-3-2026-05-16 | follow±400 | skytracking | 56.27 | 1.407 | 179.9 | 43.21 | 33.99 | 327 | 0.20 |
| a9-3-2026-05-16 | straight±250 | current | 74.30 | 1.858 | 176.3 | 54.16 | 50.96 | 561 | 2.31 |
| a9-3-2026-05-16 | straight±250 | skytracking | 48.63 | 1.216 | 242.3 | 40.07 | 30.61 | 677 | 0.11 |
| a9-3-2026-05-16 | straight±400 | current | 76.20 | 1.905 | 187.1 | 50.83 | 47.44 | 491 | 2.30 |
| a9-3-2026-05-16 | straight±400 | skytracking | 60.45 | 1.511 | 228.1 | 43.53 | 34.62 | 674 | 0.16 |
| a9-1-2026-07-11 | follow±150 | current | 22.72 | 0.568 | 108.7 | 26.04 | 23.66 | 152 | 1.97 |
| a9-1-2026-07-11 | follow±150 | skytracking | 2.62 | 0.066 | 10.9 | 3.07 | 2.07 | 133 | 0.10 |
| a9-1-2026-07-11 | follow±250 | current | 27.45 | 0.686 | 122.0 | 22.95 | 21.31 | 211 | 1.94 |
| a9-1-2026-07-11 | follow±250 | skytracking | 4.02 | 0.101 | 23.2 | 3.81 | 2.78 | 209 | 0.11 |
| a9-1-2026-07-11 | follow±400 | current | 30.53 | 0.763 | 146.6 | 21.07 | 19.32 | 324 | 1.96 |
| a9-1-2026-07-11 | follow±400 | skytracking | 7.75 | 0.194 | 31.0 | 5.44 | 4.41 | 328 | 0.14 |
| a9-1-2026-07-11 | straight±250 | current | 42.04 | 1.051 | 199.3 | 27.22 | 25.78 | 503 | 1.91 |
| a9-1-2026-07-11 | straight±250 | skytracking | 38.41 | 0.960 | 225.8 | 10.60 | 9.62 | 796 | 0.09 |
| a9-1-2026-07-11 | straight±400 | current | 39.30 | 0.982 | 201.0 | 22.91 | 20.69 | 547 | 1.95 |
| a9-1-2026-07-11 | straight±400 | skytracking | 24.07 | 0.602 | 158.3 | 7.52 | 6.45 | 710 | 0.11 |
| a9-1-fixed-2026-10-17 | follow±150 | current | 0.86 | 0.022 | 3.7 | 1.36 | 0.01 | 26 | 1.84 |
| a9-1-fixed-2026-10-17 | follow±150 | skytracking | 4.16 | 0.104 | 27.7 | 9.73 | 5.79 | 67 | 0.08 |
| a9-1-fixed-2026-10-17 | follow±250 | current | 0.00 | 0.000 | 0.0 | 0.00 | 0.00 | 6 | 1.80 |
| a9-1-fixed-2026-10-17 | follow±250 | skytracking | 4.16 | 0.104 | 27.7 | 9.73 | 5.79 | 67 | 0.12 |
| a9-1-fixed-2026-10-17 | follow±400 | current | 0.55 | 0.014 | 2.7 | 1.34 | 0.01 | 26 | 1.74 |
| a9-1-fixed-2026-10-17 | follow±400 | skytracking | 4.17 | 0.104 | 27.7 | 9.73 | 5.79 | 67 | 0.15 |
| a9-1-fixed-2026-10-17 | straight±250 | current | 0.00 | 0.000 | 0.0 | 0.00 | 0.00 | 6 | 1.78 |
| a9-1-fixed-2026-10-17 | straight±250 | skytracking | 4.16 | 0.104 | 27.7 | 9.73 | 5.79 | 67 | 0.11 |
| a9-1-fixed-2026-10-17 | straight±400 | current | 0.00 | 0.000 | 0.0 | 0.00 | 0.00 | 6 | 1.77 |
| a9-1-fixed-2026-10-17 | straight±400 | skytracking | 4.17 | 0.104 | 27.7 | 9.73 | 5.79 | 67 | 0.15 |
| a7riii-1-aurora-2026-08-15 | follow±150 | current | 2.02 | 0.038 | 9.0 | 4.21 | 3.97 | 41 | 1.96 |
| a7riii-1-aurora-2026-08-15 | follow±150 | skytracking | 5.51 | 0.104 | 32.0 | 8.71 | 6.45 | 104 | 0.16 |
| a7riii-1-aurora-2026-08-15 | follow±250 | current | 2.60 | 0.049 | 7.0 | 4.26 | 4.02 | 43 | 2.02 |
| a7riii-1-aurora-2026-08-15 | follow±250 | skytracking | 7.37 | 0.139 | 34.0 | 9.88 | 7.57 | 232 | 0.21 |
| a7riii-1-aurora-2026-08-15 | follow±400 | current | 3.06 | 0.058 | 22.0 | 6.01 | 4.54 | 49 | 2.05 |
| a7riii-1-aurora-2026-08-15 | follow±400 | skytracking | 127.69 | 2.407 | 351.0 | 44.83 | 44.39 | 390 | 0.24 |
| a7riii-1-aurora-2026-08-15 | straight±250 | current | 2.48 | 0.047 | 7.0 | 4.28 | 3.97 | 44 | 2.05 |
| a7riii-1-aurora-2026-08-15 | straight±250 | skytracking | 9.04 | 0.170 | 83.0 | 10.36 | 8.07 | 251 | 0.19 |
| a7riii-1-aurora-2026-08-15 | straight±400 | current | 2.51 | 0.047 | 7.0 | 4.30 | 3.97 | 45 | 2.01 |
| a7riii-1-aurora-2026-08-15 | straight±400 | skytracking | 57.72 | 1.088 | 351.0 | 24.91 | 22.81 | 390 | 0.22 |
| fx3-1-2026-10-17 | follow±150 | current | 0.55 | 0.020 | 5.0 | 0.40 | 0.00 | 12 | 1.97 |
| fx3-1-2026-10-17 | follow±150 | skytracking | 2.31 | 0.081 | 3.0 | 2.62 | 1.86 | 44 | 0.04 |
| fx3-1-2026-10-17 | follow±250 | current | 0.55 | 0.020 | 5.0 | 0.40 | 0.00 | 12 | 2.06 |
| fx3-1-2026-10-17 | follow±250 | skytracking | 2.30 | 0.081 | 3.0 | 2.62 | 1.86 | 44 | 0.06 |
| fx3-1-2026-10-17 | follow±400 | current | 0.55 | 0.020 | 5.0 | 0.40 | 0.00 | 12 | 1.97 |
| fx3-1-2026-10-17 | follow±400 | skytracking | 10.79 | 0.381 | 42.0 | 7.15 | 6.37 | 215 | 0.07 |
| fx3-1-2026-10-17 | straight±250 | current | 0.55 | 0.020 | 5.0 | 0.40 | 0.00 | 12 | 1.94 |
| fx3-1-2026-10-17 | straight±250 | skytracking | 4.00 | 0.141 | 4.0 | 3.82 | 3.07 | 148 | 0.05 |
| fx3-1-2026-10-17 | straight±400 | current | 0.55 | 0.020 | 5.0 | 0.40 | 0.00 | 12 | 1.96 |
| fx3-1-2026-10-17 | straight±400 | skytracking | 10.32 | 0.365 | 43.0 | 7.31 | 6.42 | 215 | 0.07 |
| a7sii-1-2023-09-16 | follow±150 | current | 18.86 | 0.666 | 116.0 | 26.49 | 21.51 | 150 | 2.29 |
| a7sii-1-2023-09-16 | follow±150 | skytracking | 41.31 | 1.459 | 88.0 | 68.14 | 61.67 | 184 | 0.05 |
| a7sii-1-2023-09-16 | follow±250 | current | 26.41 | 0.932 | 142.0 | 28.73 | 27.92 | 191 | 2.19 |
| a7sii-1-2023-09-16 | follow±250 | skytracking | 37.78 | 1.334 | 92.0 | 66.08 | 59.43 | 123 | 0.06 |
| a7sii-1-2023-09-16 | follow±400 | current | 18.34 | 0.648 | 104.0 | 24.98 | 22.81 | 149 | 2.22 |
| a7sii-1-2023-09-16 | follow±400 | skytracking | 37.84 | 1.336 | 92.0 | 66.08 | 59.43 | 123 | 0.07 |
| a7sii-1-2023-09-16 | straight±250 | current | 26.32 | 0.929 | 136.0 | 32.26 | 30.19 | 164 | 3.88 |
| a7sii-1-2023-09-16 | straight±250 | skytracking | 103.72 | 3.663 | 382.0 | 87.57 | 82.19 | 430 | 0.05 |
| a7sii-1-2023-09-16 | straight±400 | current | 12.24 | 0.432 | 67.0 | 24.69 | 20.17 | 106 | 2.37 |
| a7sii-1-2023-09-16 | straight±400 | skytracking | 83.35 | 2.943 | 463.0 | 78.40 | 71.67 | 511 | 0.05 |

### Every pair (mean |error| px: current / skytracking)

| group | frame | follow±150 | follow±250 | follow±400 | straight±250 | straight±400 |
|---|---|---|---|---|---|---|
| DEMO_PREP-a7riii-2 | image_0001.jpg | 62.5 / 1.8 | 73.3 / 1.8 | 80.3 / 1.8 | 94.5 / 1.8 | 96.2 / 1.8 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00001.tiff | 17.9 / 10.9 | 13.4 / 11.3 | 17.9 / 11.3 | 17.9 / 11.3 | 17.9 / 11.3 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00165.tiff | 20.9 / 2.5 | 20.9 / 2.5 | 20.9 / 3.6 | 22.3 / 7.6 | 20.9 / 2.5 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00328.tiff | 26.4 / 2.2 | 27.0 / 2.2 | 26.4 / 2.2 | 35.4 / 21.0 | 27.0 / 2.8 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00492.tiff | 30.3 / 2.2 | 42.7 / 2.2 | 62.4 / 5.3 | 43.5 / 35.5 | 55.2 / 8.8 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00655.tiff | 6.5 / 3.1 | 10.1 / 3.1 | 7.1 / 3.1 | 10.9 / 7.0 | 9.6 / 6.4 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00819.tiff | 11.4 / 3.4 | 13.8 / 8.4 | 21.0 / 10.7 | 17.8 / 5.0 | 14.8 / 34.9 |
| a9-2-aurora-topaz-2024-03-16 | LRT_00982.tiff | 23.6 / 2.8 | 23.2 / 2.8 | 25.0 / 8.5 | 21.4 / 4.2 | 23.2 / 13.7 |
| a9-2-aurora-topaz-2024-03-16 | LRT_01146.tiff | 25.6 / 3.5 | 25.2 / 16.7 | 25.6 / 50.6 | 25.6 / 14.0 | 25.6 / 62.4 |
| a9-2-aurora-topaz-2024-03-16 | LRT_01309.tiff | 14.5 / 13.7 | 15.0 / 66.4 | 15.0 / 201.1 | 14.5 / 73.6 | 14.5 / 192.4 |
| a9-2-aurora-topaz-2024-03-16 | LRT_01473.tiff | 31.3 / 12.0 | 29.5 / 68.8 | 30.4 / 210.4 | 31.9 / 99.9 | 31.8 / 208.9 |
| a9-2-aurora-topaz-2024-03-16 | LRT_01636.tiff | 29.1 / 31.9 | 29.3 / 78.1 | 29.3 / 206.0 | 28.7 / 112.4 | 29.3 / 220.4 |
| a9-2-aurora-topaz-2024-03-16 | LRT_01800.tiff | 24.8 / 3.4 | 28.8 / 20.3 | 24.9 / 35.7 | 28.8 / 35.2 | 28.8 / 35.8 |
| a9-2-2024-03-16 | image_0001.tiff | 14.9 / 9.2 | 14.3 / 9.0 | 14.9 / 9.0 | 14.9 / 9.0 | 14.9 / 9.0 |
| a9-2-2024-03-16 | image_0151.tiff | 21.4 / 3.9 | 21.3 / 4.7 | 21.4 / 8.3 | 22.1 / 9.4 | 21.4 / 6.5 |
| a9-2-2024-03-16 | image_0301.tiff | 25.8 / 3.2 | 25.4 / 5.2 | 25.4 / 5.4 | 31.7 / 27.0 | 25.4 / 4.9 |
| a9-2-2024-03-16 | image_0451.tiff | 19.6 / 3.2 | 19.7 / 3.2 | 19.9 / 3.2 | 38.4 / 33.3 | 20.8 / 7.6 |
| a9-2-2024-03-16 | image_0601.tiff | 7.6 / 3.8 | 7.6 / 3.8 | 7.6 / 3.8 | 14.4 / 14.1 | 7.5 / 3.8 |
| a9-2-2024-03-16 | image_0751.tiff | 12.1 / 5.5 | 11.6 / 5.5 | 12.1 / 5.5 | 11.9 / 6.1 | 11.6 / 5.5 |
| a9-2-2024-03-16 | image_0901.tiff | 14.6 / 4.6 | 14.6 / 4.6 | 14.6 / 4.6 | 16.1 / 4.6 | 13.4 / 4.6 |
| a9-2-2024-03-16 | image_1050.tiff | 25.3 / 5.9 | 26.1 / 5.9 | 25.3 / 5.9 | 25.3 / 5.9 | 25.3 / 5.9 |
| a9-2-2024-03-16 | image_1200.tiff | 11.7 / 2.6 | 11.7 / 4.6 | 12.1 / 36.6 | 12.0 / 5.7 | 12.0 / 43.6 |
| a9-2-2024-03-16 | image_1350.tiff | 22.1 / 4.3 | 21.9 / 17.4 | 22.0 / 68.1 | 22.1 / 19.6 | 21.9 / 70.5 |
| a9-2-2024-03-16 | image_1500.tiff | 27.6 / 6.2 | 27.6 / 33.0 | 27.4 / 117.7 | 28.6 / 68.5 | 27.6 / 112.2 |
| a9-2-2024-03-16 | image_1650.tiff | 22.8 / 7.9 | 22.5 / 20.5 | 22.7 / 63.2 | 22.8 / 43.7 | 22.7 / 72.7 |
| a9-2-2024-03-16 | image_1800.tiff | 23.7 / 2.8 | 24.7 / 4.3 | 23.7 / 14.2 | 23.7 / 14.2 | 23.7 / 14.2 |
| a9-1-2025-03-01 | image_0001.tiff | 0.7 / 2.3 | 0.7 / 2.3 | 0.7 / 2.3 | 42.7 / 57.7 | 1.0 / 9.2 |
| a9-1-2025-03-01 | image_0170.tiff | 11.2 / 2.2 | 11.4 / 4.1 | 13.2 / 29.1 | 42.2 / 99.5 | 11.5 / 129.0 |
| a9-1-2025-03-01 | image_0340.tiff | 7.4 / 5.9 | 7.4 / 16.6 | 7.4 / 78.6 | 9.5 / 47.9 | 7.9 / 113.6 |
| a9-1-2025-03-01 | image_0509.tiff | 9.0 / 9.7 | 8.4 / 21.4 | 9.0 / 78.0 | 9.1 / 31.2 | 9.0 / 65.0 |
| a9-1-2025-03-01 | image_0679.tiff | 4.1 / 2.4 | 4.1 / 3.7 | 4.1 / 16.3 | 4.1 / 2.9 | 4.1 / 16.4 |
| a9-1-2025-03-01 | image_0848.tiff | 3.7 / 12.8 | 3.7 / 26.0 | 3.7 / 52.7 | 2.2 / 30.2 | 2.2 / 54.0 |
| a9-1-2025-03-01 | image_1018.tiff | 2.2 / 24.6 | 2.2 / 62.3 | 2.2 / 107.4 | 2.2 / 73.2 | 2.2 / 99.0 |
| a9-1-2025-03-01 | image_1187.tiff | 8.6 / 7.6 | 8.0 / 11.6 | 8.0 / 37.0 | 47.1 / 70.7 | 25.2 / 106.2 |
| a9-1-2025-03-01 | image_1357.tiff | 4.7 / 30.5 | 4.7 / 64.1 | 4.6 / 109.6 | 107.5 / 276.4 | 44.1 / 254.9 |
| a9-1-2025-03-01 | image_1526.tiff | 57.9 / 22.4 | 78.4 / 35.4 | 120.9 / 83.9 | 88.8 / 227.2 | 162.4 / 209.9 |
| a9-1-2025-03-01 | image_1696.tiff | 19.0 / 25.1 | 19.1 / 37.0 | 19.3 / 61.3 | 52.5 / 192.5 | 22.4 / 138.8 |
| a9-1-2025-03-01 | image_1865.tiff | 38.8 / 28.3 | 55.7 / 47.5 | 60.0 / 82.5 | 47.3 / 128.0 | 65.7 / 119.9 |
| a9-3-2026-05-16 | image_0001.tiff | 5.7 / 19.2 | 5.0 / 66.6 | 4.9 / 157.6 | 5.0 / 72.7 | 4.9 / 148.5 |
| a9-3-2026-05-16 | image_0157.tiff | 88.8 / 30.5 | 159.3 / 72.2 | 218.2 / 108.7 | 157.7 / 70.5 | 241.8 / 124.1 |
| a9-3-2026-05-16 | image_0313.tiff | 9.8 / 22.4 | 8.1 / 34.3 | 108.3 / 89.2 | 8.1 / 28.2 | 9.8 / 81.5 |
| a9-3-2026-05-16 | image_0470.tiff | 18.9 / 5.5 | 15.5 / 11.3 | 17.6 / 20.1 | 18.1 / 11.1 | 18.7 / 16.7 |
| a9-3-2026-05-16 | image_0626.tiff | 110.2 / 5.2 | 24.6 / 6.2 | 26.2 / 11.2 | 24.1 / 6.2 | 26.2 / 11.2 |
| a9-3-2026-05-16 | image_0782.tiff | 110.2 / 25.3 | 139.6 / 33.2 | 140.3 / 46.4 | 155.5 / 32.2 | 154.8 / 38.0 |
| a9-3-2026-05-16 | image_0938.tiff | 33.7 / 36.4 | 58.9 / 44.7 | 94.7 / 57.5 | 63.1 / 65.9 | 136.5 / 71.7 |
| a9-3-2026-05-16 | image_1095.tiff | 96.4 / 28.3 | 133.8 / 35.2 | 173.1 / 42.8 | 252.4 / 116.3 | 124.1 / 76.1 |
| a9-3-2026-05-16 | image_1251.tiff | 10.8 / 10.7 | 10.9 / 12.2 | 10.3 / 20.0 | 20.7 / 58.7 | 10.8 / 27.9 |
| a9-3-2026-05-16 | image_1407.tiff | 34.3 / 9.2 | 34.3 / 9.2 | 34.3 / 9.2 | 38.2 / 24.6 | 34.3 / 8.9 |
| a9-1-2026-07-11 | image_0001.tiff | 17.4 / 1.2 | 20.7 / 1.2 | 21.1 / 1.2 | 21.1 / 1.2 | 20.7 / 1.2 |
| a9-1-2026-07-11 | image_0165.tiff | 7.7 / 6.9 | 7.5 / 6.9 | 7.1 / 6.9 | 9.5 / 6.9 | 7.5 / 6.9 |
| a9-1-2026-07-11 | image_0329.tiff | 31.0 / 4.5 | 71.2 / 9.5 | 63.7 / 16.4 | 87.5 / 65.8 | 82.0 / 6.5 |
| a9-1-2026-07-11 | image_0493.tiff | 64.5 / 5.1 | 81.8 / 10.7 | 113.7 / 12.1 | 144.6 / 37.5 | 161.8 / 7.4 |
| a9-1-2026-07-11 | image_0657.tiff | 19.4 / 1.1 | 1.9 / 1.1 | 1.9 / 10.9 | 47.1 / 162.4 | 17.2 / 134.1 |
| a9-1-2026-07-11 | image_0820.tiff | 18.2 / 1.2 | 18.8 / 1.2 | 19.1 / 11.8 | 25.7 / 63.0 | 17.3 / 50.5 |
| a9-1-2026-07-11 | image_0984.tiff | 21.4 / 1.1 | 26.9 / 3.1 | 29.6 / 7.9 | 15.3 / 1.1 | 29.2 / 7.4 |
| a9-1-2026-07-11 | image_1235.tiff | 16.4 / 1.6 | 12.1 / 1.6 | 12.5 / 1.6 | 18.9 / 1.6 | 11.7 / 1.6 |
| a9-1-2026-07-11 | image_1312.tiff | 8.5 / 0.9 | 6.2 / 0.9 | 6.2 / 0.9 | 8.5 / 6.1 | 6.2 / 0.9 |
| a9-1-fixed-2026-10-17 | LRT_00001.tif | 0.3 / 5.4 | 0.0 / 5.4 | 0.0 / 5.4 | 0.0 / 5.4 | 0.0 / 5.4 |
| a9-1-fixed-2026-10-17 | LRT_00100.tif | 0.6 / 2.8 | 0.0 / 2.8 | 0.0 / 2.8 | 0.0 / 2.8 | 0.0 / 2.8 |
| a9-1-fixed-2026-10-17 | LRT_00199.tif | 1.7 / 4.4 | 0.0 / 4.4 | 1.7 / 4.4 | 0.0 / 4.4 | 0.0 / 4.4 |
| a7riii-1-aurora-2026-08-15 | image_1383.tiff | 2.0 / 5.5 | 2.6 / 7.4 | 3.1 / 127.7 | 2.5 / 9.0 | 2.5 / 57.7 |
| fx3-1-2026-10-17 | image_0566.jpg | 0.6 / 2.3 | 0.6 / 2.3 | 0.6 / 10.8 | 0.6 / 4.0 | 0.6 / 10.3 |
| a7sii-1-2023-09-16 | image_0001.jpg | 18.9 / 41.3 | 26.4 / 37.8 | 18.3 / 37.8 | 26.3 / 103.7 | 12.2 / 83.3 |


## Failure modes of sky tracking (losing groups)

I looked at downscaled originals and their painted masks for the worst frames; the causes below are read from the scene
plus where the error is (wide band only, one frame in a sequence), not from an overlay of the detections, so treat them as
likely rather than proven.

- **a9-2-aurora-topaz (stars, Milky Way, snow, dark foreground):** equal at ±250 (23.6 vs 23.2 px), much worse at ±400 and straight bands
  (62 to 67 px). Frames 1309, 1473, 1636 have 200 px mean error at ±400: a Milky Way/airglow band lies on the ridge, snow patches on the
  peaks are brighter than the sky, and below the ridge is a second dark edge (dark plain), so a wide band gives the tracker room to
  leave the sky at the glow or the snow, or to go past the ridge to the plain. Narrow bands hide this.
- **a9-2 (same night as the topaz run, original frames):** wins at ±150/±250, loses 1.39x/1.45x at ±400 for the same reasons.
- **a9-1-2025-03-01 (low clouds, ground glow, ridge against dark foreground):** loses from ±250 up and is 3x to 4x worse in straight bands.
  Frames 1357, 1018, 1526 have dark cloud banks and a lit horizon glow above the ridge; the tracker treats the cloud edge as "not sky"
  and stops there, up to 276 px above the ridge, when the band reaches the cloud.
- **a7sii-1 (dusk, strong orange glow gradient, low clouds; one frame):** 38 to 104 px. The sky changes steeply with row near the horizon,
  so the running sky estimate falls behind and the Lab distance trips early.
- **a7riii-1 aurora (black-clipped ground under red glow; one frame):** fine at ±250 (7.4 px) but 128 px at follow±400 and 58 px at
  straight±400: with clipped black ground there is no edge, and a wide band lets the tracker stop at the glow instead.
- **fx3-1 (one frame) and FIXED a9-1 (3 frames):** sky tracking is 2 to 4 px off, but the current fit is 0.0 to 1.7 px. The current fit
  being almost exactly the reference suggests these references were produced from that fit (0.0 mean at ±250 on all three FIXED frames),
  so the comparison is biased to the current fit there; I could not confirm this. Even so, sky tracking is 4 px off on a clean
  ridge, probably the spike filter/median window smoothing the edge, which is a tuning matter.
- Where sky tracking wins (a9-3: 19 vs 52 px at follow±150; a9-1-2026-07-11: 2.6 vs 22.7; DEMO_PREP: 1.8 vs 62): the current fit is
  dominated by its own detector choosing a cloud or glow edge far from the band centre (up to 250 px), then clamped to the band edge,
  so its error grows with the band width. Sky tracking's error also grows with band width, but more slowly on those sequences.

Common thread: sky tracking is good when the band is tight and the sky above it is smooth, and degrades as the band widens to include
anything that is not the horizon (clouds, glow, snow, a second edge). Its error grows faster with band width than the current fit's
on the sequences where the current fit is already fairly good. Tuning (a clouds/glow guard, lower sensitivity to gradients) is out of scope here.

## Verdict

Rule: ADOPT if sky tracking's mean error is lower than the current fit's on every sequence group for `follow±250`, and not worse than 1.25x on any group for any band.

VERDICT: REJECT

- a9-2-aurora-topaz-2024-03-16: follow±250 skytracking 23.6 px vs current 23.2 px
- a9-2-aurora-topaz-2024-03-16: follow±400 skytracking 62.4 px > 1.25 x current 25.5 px
- a9-2-aurora-topaz-2024-03-16: straight±250 skytracking 35.5 px > 1.25 x current 24.9 px
- a9-2-aurora-topaz-2024-03-16: straight±400 skytracking 66.7 px > 1.25 x current 24.9 px
- a9-2-2024-03-16: follow±400 skytracking 26.6 px > 1.25 x current 19.2 px
- a9-2-2024-03-16: straight±400 skytracking 27.8 px > 1.25 x current 19.1 px
- a9-1-2025-03-01: follow±250 skytracking 27.7 px vs current 17.0 px
- a9-1-2025-03-01: follow±250 skytracking 27.7 px > 1.25 x current 17.0 px
- a9-1-2025-03-01: follow±400 skytracking 61.6 px > 1.25 x current 21.1 px
- a9-1-2025-03-01: straight±250 skytracking 103.1 px > 1.25 x current 37.9 px
- a9-1-2025-03-01: straight±400 skytracking 109.7 px > 1.25 x current 29.8 px
- a9-1-fixed-2026-10-17: follow±250 skytracking 4.2 px vs current 0.0 px
- a9-1-fixed-2026-10-17: follow±150 skytracking 4.2 px > 1.25 x current 0.9 px
- a9-1-fixed-2026-10-17: follow±250 skytracking 4.2 px > 1.25 x current 0.0 px
- a9-1-fixed-2026-10-17: follow±400 skytracking 4.2 px > 1.25 x current 0.6 px
- a9-1-fixed-2026-10-17: straight±250 skytracking 4.2 px > 1.25 x current 0.0 px
- a9-1-fixed-2026-10-17: straight±400 skytracking 4.2 px > 1.25 x current 0.0 px
- a7riii-1-aurora-2026-08-15: follow±250 skytracking 7.4 px vs current 2.6 px
- a7riii-1-aurora-2026-08-15: follow±150 skytracking 5.5 px > 1.25 x current 2.0 px
- a7riii-1-aurora-2026-08-15: follow±250 skytracking 7.4 px > 1.25 x current 2.6 px
- a7riii-1-aurora-2026-08-15: follow±400 skytracking 127.7 px > 1.25 x current 3.1 px
- a7riii-1-aurora-2026-08-15: straight±250 skytracking 9.0 px > 1.25 x current 2.5 px
- a7riii-1-aurora-2026-08-15: straight±400 skytracking 57.7 px > 1.25 x current 2.5 px
- fx3-1-2026-10-17: follow±250 skytracking 2.3 px vs current 0.6 px
- fx3-1-2026-10-17: follow±150 skytracking 2.3 px > 1.25 x current 0.6 px
- fx3-1-2026-10-17: follow±250 skytracking 2.3 px > 1.25 x current 0.6 px
- fx3-1-2026-10-17: follow±400 skytracking 10.8 px > 1.25 x current 0.6 px
- fx3-1-2026-10-17: straight±250 skytracking 4.0 px > 1.25 x current 0.6 px
- fx3-1-2026-10-17: straight±400 skytracking 10.3 px > 1.25 x current 0.6 px
- a7sii-1-2023-09-16: follow±250 skytracking 37.8 px vs current 26.4 px
- a7sii-1-2023-09-16: follow±150 skytracking 41.3 px > 1.25 x current 18.9 px
- a7sii-1-2023-09-16: follow±250 skytracking 37.8 px > 1.25 x current 26.4 px
- a7sii-1-2023-09-16: follow±400 skytracking 37.8 px > 1.25 x current 18.3 px
- a7sii-1-2023-09-16: straight±250 skytracking 103.7 px > 1.25 x current 26.3 px
- a7sii-1-2023-09-16: straight±400 skytracking 83.3 px > 1.25 x current 12.2 px
