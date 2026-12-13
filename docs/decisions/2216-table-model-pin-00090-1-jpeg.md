# 2216: Table model, pin 00090-1, JPEG vs 16-bit (#2475): cause not yet measured

## Status
Open. This task step had no way to run the cli on marmot or reach the a7sii_10 data (builds are refused on the
coordinator), so none of the requested measurements was taken. No cause is claimed here.

## Known from the record (2162, CI run 48676940561)
- JPEG: one group of 3,154 px touches 00090-1, decided keep, score -0.12 (-0.16 in the pin note); median ratio
  1.024 / 1.023 on macos-15 / ubuntu-24.04.
- 16-bit: the same models pass autoPreservationKeepsAirplanesOutBit16 (42/42).
- Pin 00090-1 is already dropped from `gherkin/removal-pins.json` (2026-12-11), so it no longer blocks re-shipping;
  the refit still needs the cause.

## Method to settle it
`scripts/exit/s2441-manual.sh` (marmot, CPU merge) attaches the two reverted models uncommitted, runs both datasets
with `-c automatic:true -w -W --keep-temp-files`, and leaves the outlier CSVs and paint data for the comparison
listed at its end (blob IoU/size, 35 features side by side, per-tree contributions, single-feature flips).
Candidate causes to tell apart: input precision (8-bit/JPEG noise in a brightness or line-fit feature), a blob that
merges differently, an unstable feature. Fix by cause: StarCore feature change, JPEG training rows, or model-side.

## Not done
No StarCore change, no model files committed.
