# 2868: Re-ship the table outlier models (#2480): not shipped, gate not run

## Status
Blocked. No model files are committed; `StarCore/Sources/StarCore/Resources/Classifiers/` holds only `README.md`.

## Why nothing shipped
- The gate (`gherkin/measure-classifier.sh`, both arms, on a node) needs the cli built with the models bundled,
  `a7sii_10` / `a7sii_10_16bit` data and the CPU merge. This task step cannot build or run on the coordinator, so
  no gate table exists. Shipping without one repeats 2162.
- The ticket's prerequisites are not on develop: no refit models are checked in (`score_models.py` only names them),
  and the pin 00090-1 diagnosis is still unmeasured (decision 2216; `scripts/exit/s2441-manual.sh` was never run).
- The ticket's numbers are stale: the pins are now 38, not 42 (decision 2482), and
  `unchanged_outside_max_area` is 66,000, not 25,000. The first models measured about 43,700 px outside the trails
  (2162), within 66,000 but far above 25,000. Whether to hold the old 25,000 or re-measure on purpose is the
  owner's call.

## Next steps
1. On marmot, run `scripts/exit/s2441-manual.sh` to get the 00090-1 cause; do the refit on 1.0 blobs.
2. Restore the models, parity files and `ShippedClassifierModelsTests` from e9a89b2bb (or use the refit), build the cli
   after they are in place, run `gherkin/measure-classifier.sh <out>` for both arms.
3. Ship only if the table arm has no pin failures (JPEG and 16-bit) and stays within the threshold chosen; then run
   `ab_run.sh` / `ab_summary.py`, write `decision_tree_generator/trainer/models/README.md`, and retire or adjust
   `scripts/exit/s2387.sh` (it asserts the model files are absent).
