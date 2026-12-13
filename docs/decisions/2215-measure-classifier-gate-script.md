# 2215: one command measures a classifier change against the Gherkin removal gate (#2474)

## Why
Decision 2162 reverted the table outlier models because two cli removal features went red after landing; the A/B before landing
scored only against old hand labels. `gherkin/measure-removal.sh` runs the verifier with `--report-only` and without pins, so it
cannot reproduce the features' verdicts.

## Change
`gherkin/measure-classifier.sh <out-dir>` runs `legacy` (`STAR_CLASSIFIER=legacy`) and `table` arms, each over: selective on
a7sii_10_16bit (airplanes with `--pins-only` and pins; `--unchanged-outside`) and automatic:true on a7sii_10 and a7sii_10_16bit
(`--aggregate` and pins). Options copied from `CliFeatureRunner.runVerifier`/`trailsRemoved`/`nothingElseChanged`; star runs with
`--language en -l info --keep-temp-files -w` and the CPU flags. The table arm is "not measured" when no model files ship or the
star log does not say it loaded table models. `--temp` is left out (diagnosis only).

## Not proven here
The script was written and syntax-checked on the coordinator Mac, which cannot run star. Acceptance runs A1 (develop) and A2
(models from e9a89b2bb copied in, cli rebuilt) must be done on a node.
