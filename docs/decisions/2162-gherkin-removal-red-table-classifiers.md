# 2162: Gherkin cli removal features red on develop; table classifiers un-shipped (#2305)

## Symptom
Run 48676940561 (commit 1215aa02), Gherkin/cli ubuntu and windows, shard 1 and 2:
- `autoPreservationKeepsAirplanesOutJpeg`: `summary: objects=240 passed=216 failed=10 ... pinsChecked=42 pinsFailed=1`
  (pin 00090-1 lost). Pass fraction 0.956 is fine; the pin is what fails it.
- `selectiveRemovesOnlyTrails`: total changed area outside the labelled trails ~43,680 px over 19 frames
  against a limit of 25,000 (earlier ubuntu measurement 15,172, worst frame 7,774).

## Evidence
- `unchanged-outside.json` (artifact `gherkin-cli-linux-shard-2-artifacts`): frame LRT_00080 alone has
  components of 7,647 px (x 3587-3900, y 251-513) and 4,628 px (x 3265-3381, y 0-229). They sit at the top of
  the 2832 px tall frame, in the sky, not in the ground band. That is not what a horizon-mask change would
  move; it is the classifier removing objects nobody labelled.
- Log lines for the failed pins read `why: misclassified: 1 group(s) touch it and all were decided keep: ...
  classifier -0.12` (e.g. a 3,180 px group): the trail is joined to something the classifier rates keep, while
  elsewhere it removes far more.
- #2122 (decision 1921) reverted only the matrix Hough tiling (fe383a1bf, 14:58 on 2026-12-08). The first
  change to the classifier after it is e9a89b2bb ("Ship the first table outlier classifiers", 17:59 the same
  day): two LightGBM models replace the generated forests in every client. Its own A/B
  (`decision_tree_generator/trainer/models/ab.md`, a7sii window) shows 344 removed blobs against 83, which is
  the "removal much more aggressive" pattern here (216 removed objects against the 188 baseline, collateral ~3x).
  That commit measured no gherkin/measure-removal.sh run.
- The horizon commits that also landed later (6bb811653 selfScore, fc45ea5c0 / d469922eb / f491b981f spike guard)
  were not touched: nothing in the artifacts points at the ground band.

## Change
`git revert e9a89b2bb`: the two model files, their parity test and the trainer reports are removed.
`registerOutlierClassifiers` finds no bundled model and falls back to the generated forests (its existing
`no model for ...` path); `Resources/Classifiers/README.md` stays so the resource directory still ships.
Thresholds (`removal-thresholds.json`) and pins (`removal-pins.json`) are untouched.

## Not proven here
This Mac cannot run Gherkin; the attribution rests on the artifacts and the commit order, not on a run of the
parent. Ubuntu Gherkin/cli on CI after landing is the proof (`pinsFailed=0`, outside-trail area <= 25,000).
If it is still red, the horizon commits above are next.

## Follow-up
Re-ship the table models only after `gherkin/measure-removal.sh` on a7sii_10 (automatic and selective) holds
42/42 pins and outside-trail change <= 25,000, or after the pins and threshold are re-measured on purpose.
