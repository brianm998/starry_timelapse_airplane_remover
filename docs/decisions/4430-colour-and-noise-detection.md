# 4430 — colour only for clearly coloured pixels, and a level that rises with noise

Task #4553. Measurements: docs/stages/s4677.md.

## Decision

1. The subtraction stays a grey difference. A pixel takes its largest channel difference only when that is above 6000 on
   the 16 bit scale and it is clearly coloured: above 3 times the grey difference (in BGR order a nearly pure red is 3.3
   times, blue 8.8), or green above 3 times both red and blue (green never reaches 3 times grey). On a noisy frame the
   6000 rises to 6 times the median largest-channel difference, so noise is not taken for colour.
2. A blob processor's `minPixelIntensity` is a floor. The level is the larger of it and 6 times the upper quartile of the
   subtraction's sky values (all of them, so a frame without noise reads 0).
3. `outlierAlgorithmVersion` goes to 3: a sequence processed before rebuilds its subtraction images and outliers, which
   discards stored outliers including the user's choices on them. It should land before the models are refitted.

## Why

The owner chose a boost for clearly coloured pixels only (2026-12-29), with the pins holding and existing results
unchanged. Taking the largest channel everywhere finds more trails but raises the noise enough that the current
classifiers keep trails they remove today, and 4 pins fail.

## Cost

The cut is narrow. A red light with more than about 6% as much green, or a green one with more than a third as much red
or blue, is treated as before. Lower ratios found more missed trails (before #4726, no blob on a7sii_10 fell from 84 to 79
at 2 times grey) but lose removals with today's classifiers. Even at 3 times, one faint object of 226 flips to kept in one
run (16 bit automatic:true) while another is gained. Measure the cut again after the refit.

No refit has shipped (#4554, decision 4513; #4863, decision 4605), so the re-measurement was not run (#4777, owner
decision) and the cut stays at 3 times grey. A later change that ships refitted models should measure 2 times grey and
the channel-dominance rule (one channel at least N times the next) again, with `gherkin/measure-removal.sh` and
`MEASURE_TEMP=1`, and take the wider cut if nothing is lost.
