# End-to-end A/B of the first models, 2026-12-08

Today's cli (develop `19b5cec69` plus the two model files), release build, run on marmot with
`decision_tree_generator/experiments/ab_run.sh`: `-c selective -w --keep-temp-files -s` over a copied window of
original frames, once with `STAR_CLASSIFIER=legacy` (the generated forests, as 1.0.0 runs them) and once with
the models in `StarCore/Sources/StarCore/Resources/Classifiers/`. Scored by `ab_score.py` against the star 0.7.0
hand labels of the same frames, by pixel overlap, on the frames at least five from either end of the window.

- **objects found**: labelled-remove 0.7.0 blobs touched by a blob the run removes. **recall** is that over all
  labelled removes, including the ones today's detector makes no blob for.
- **right / wrong / unlabelled**: a removed blob touches a labelled-remove blob / only labelled-keep blobs / no
  labelled blob. **precision** is right over right plus wrong.
- Windows: for each sequence the 40 frames with the most labelled removals, plus one unselected stretch for
  a7sii-2, fx3-2 and a9-2. The 42 MP window is 30 frames (disk). a9-2 frames 1076–1125 were tried first as the
  unselected stretch and 1.0 could not align them ("no usable star alignment was found"), in either arm.

| window | frames | labelled removes | arm | objects found | recall | removed blobs | right | wrong | unlabelled | precision | trashed | kept | wall s | cpu s | peak GB |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| a7sii (97–136) | 40 | 855 | legacy | 83 | 0.10 | 43 | 43 | 0 | 0 | 1.000 | 7140 | 240 | 91 | 1192 | 10.0 |
| a7sii (97–136) | 40 | 855 | new | 344 | 0.40 | 211 | 204 | 5 | 2 | 0.976 | 6960 | 252 | 90 | 1196 | 9.1 |
| a7sii_mid (953–992) | 40 | 147 | legacy | 21 | 0.14 | 20 | 20 | 0 | 0 | 1.000 | 4381 | 200 | 72 | 1016 | 11.2 |
| a7sii_mid (953–992) | 40 | 147 | new | 88 | 0.60 | 103 | 101 | 0 | 2 | 1.000 | 4217 | 281 | 73 | 1019 | 10.8 |
| fx3 (1627–1666) | 40 | 423 | legacy | 30 | 0.07 | 21 | 21 | 0 | 0 | 1.000 | 3507 | 200 | 42 | 572 | 10.3 |
| fx3 (1627–1666) | 40 | 423 | new | 223 | 0.53 | 175 | 171 | 3 | 1 | 0.983 | 3149 | 404 | 42 | 578 | 10.5 |
| fx3_mid (857–896) | 40 | 14 | legacy | 2 | 0.14 | 5 | 2 | 2 | 1 | 0.500 | 1711 | 277 | 36 | 471 | 9.3 |
| fx3_mid (857–896) | 40 | 14 | new | 5 | 0.36 | 5 | 5 | 0 | 0 | 1.000 | 1695 | 293 | 37 | 471 | 9.8 |
| a9 (2024–2063) | 40 | 1661 | legacy | 168 | 0.10 | 55 | 52 | 1 | 2 | 0.981 | 39536 | 1160 | 270 | 3992 | 11.1 |
| a9 (2024–2063) | 40 | 1661 | new | 897 | 0.54 | 318 | 304 | 11 | 3 | 0.965 | 38432 | 2001 | 287 | 3998 | 10.9 |
| a9_q1 (520–559) | 36 | 0 | legacy | 0 | | 284 | 0 | 238 | 46 | 0.000 | 230283 | 21929 | 378 | 5890 | 12.2 |
| a9_q1 (520–559) | 36 | 0 | new | 0 | | 3 | 0 | 2 | 1 | 0.000 | 240092 | 12401 | 389 | 5968 | 11.5 |
| a7riiia30 (895–914) | 20 | 614 | legacy | 16 | 0.03 | 37 | 10 | 3 | 24 | 0.769 | 73436 | 3286 | 220 | 3069 | 12.4 |
| a7riiia30 (895–914) | 20 | 614 | new | 141 | 0.23 | 100 | 83 | 4 | 13 | 0.954 | 72573 | 4086 | 224 | 3074 | 11.7 |
| **all** | 256 | 3714 | legacy | 320 | 0.09 | 465 | 148 | 244 | 73 | 0.378 | 359994 | 27292 | 1109 | 16203 | |
| **all** | 256 | 3714 | new | 1698 | 0.46 | 915 | 868 | 25 | 22 | 0.972 | 367118 | 19718 | 1142 | 16304 | |

Where the 3,714 labelled removes went:

| | removed | kept by the all classifier | trashed by the pre-filter | no blob in today's detector |
|---|---|---|---|---|
| legacy | 320 | 1,703 | 673 | 1,018 |
| new | 1,698 | 654 | 344 | 1,018 |

The first four windows were run twice (the first pass's blob files were deleted by a cleanup mistake): every count
came out the same.

## The 47 removals of the new models that the labels do not back

Looked at as contact sheets (`ab_render.py`: the frame before, the frame, the blob, the frame after). This is one
reading by Claude, not a second hand labelling.

| | wrong (25) | unlabelled (22) |
|---|---|---|
| lies on a visible straight streak: a real trail the old labels kept or never had as a blob | 24 | 3 |
| a 12 to 22 pixel blob on a star core or noise: a real mistake, a few pixels each | 1 | 17 |
| unclear (a slowly moving bright dot; a light on the ground at the horizon) | 0 | 2 |

The legacy arm's 238 wrong removals in a9_q1 are in a cloudy stretch; the six looked at are all pieces of cloud
edge, 180 to 3,000 pixels each.

## Which classifier ran, and feature values (`ab_verify.py`, a7sii window, a run with `-W`)

- The cli does not log its choice (the registration logs before the log handlers exist), so it was checked from
  the output: the run's score for each of the 463 decided blobs equals the all model evaluated in Python on the
  run's own feature row, to 1.1e-16. Every one scores above the trash level on the isolated model, and 99.0% of
  the 6,960 trashed blobs score at or under it (the rest are trashed by other filters).
- No blob of the run covers the same pixels as a 0.7.0 blob (0 pairs at intersection over union 0.8; 105 at 0.5).
  1.0 links the pieces of a trail into one sparse blob, often spanning much of the frame, where 0.7.0 kept compact
  pieces. So the models are scoring a different population from the one they were fitted on, and nearly every
  feature differs: on the 105 pairs the median relative difference is 0.8 for width, height and hypotenuse, 0.96
  for fillAmount, 0.92 for maxHoughTransformCount, and the five neighbour-line scores mostly disagree outright.
  On those pairs the all model removes 94 of 104 labelled removes from today's values and 104 of 104 from the
  0.7.0 values.

## Kept

`/qp/star_validated/12_08_2026-identity4/ab/`: `summary.md`, `sheets/` (the contact sheets) and
`runs-outliers.tgz` (each run's `outliers/` tree, `window.json` and scores). The copied frames were deleted.
