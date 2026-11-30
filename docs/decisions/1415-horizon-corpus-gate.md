# 1415 — what the horizon corpus gate judges

- **Two tolerance tables.** A category mean moves little, one sample moves a lot, so the parser (1.1.0) takes
  `sample_tolerances`, overriding `tolerances` metric by metric for dev samples. Rejected: a table per
  category or sample, still unneeded.
- **`null` records a metric without gating it.** The task gates mean and p95 error (exact) and sky miss and
  ground leak (approximate). `columns_off_pct`, `signed_mean_pct` and `sky_iou` stay in the baseline for
  reading. A metric with no entry at all is still an error, so a new one cannot pass unjudged.
- **A single exact sample is gated on mean column error only** (0.5). The task's "any single dev sample by at
  most 0.5" follows the mean column error; one sample's p95 jumps with a single obstruction.
- **Unreviewed masks use the exact tolerances**: corpus-eval scores them with the exact metrics.
- **Staleness is checked by the suite, before the build**, as a hash of the manifest file. Its
  `HORIZON-CORPUS-ERROR` line becomes the parser's error, so the red carries the hint.
- **The manifest stays at `horizon_test_bench/corpus/manifest.json`** (decision 1381); only the baseline and
  scripts are under `horizon_corpus/`.
- **The baseline drops frames, tags and holdout sample rows** from `results.json`.
- **Not added to the landing batch tier**: the task asks for the test step, which judges each change.
