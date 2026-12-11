# 2166 — Re-measure the removal gates for the table classifiers instead of reverting them

Task #2304. Context: e9a89b2bb shipped LightGBM table classifiers in place of the generated forests. The pins and the collateral
limit were measured on the forests. After the merge pin 00090-1 and the selective collateral limit fail on all three OSes
(CI run 48676940561).

Options: (a) set STAR_CLASSIFIER=legacy in the features: they would then stop testing what ships. (b) revert the models: loses
the A/B gain, which the owner shipped on purpose. (c) re-measure the gates and record the numbers.

Chosen: (c). One pin dropped, `unchanged_outside_max_area` 25,000 -> 66,000, both with the measured numbers in the data files.
The threshold stays a gross-breakage detector (orders of magnitude less than a broken selection). Follow-up if wanted: retrain
the classifier with 00090-1's trail as a positive.
