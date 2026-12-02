# Horizon corpus testing: planned improvements

Status: **not started, deferred by the owner (2026-12-02).** Nothing here is approved for filing.
Background and the reasoning behind each item: `docs/decisions/1550-horizon-corpus-growth.md`.
Machinery: `horizon_corpus/` (README.md), `horizon_test_bench/Sources/CorpusEval.swift`, `EvalCache.swift`.

## Where things stand

- `corpus-eval` has a per-sample result cache (landed 2026-12-02, `52f77c80e`). A new corpus sample costs
  only itself; any change to the detector code (git trees of `StarCore/Sources`, `StarCpp`, `StarDecisionTrees`,
  `horizon_test_bench/Sources`, both `Package.swift`, plus uncommitted edits) reruns every sample.
- The gate suite `test-horizon-corpus` (`gate.sh`, `run_eval.sh`, `update_baseline.sh`) scores the whole corpus
  (dev and holdout) against `horizon_corpus/baseline.json` for every task whose diff touches `horizon_test_bench/`,
  `horizon_corpus/` or a `*Horizon*` file. It is red when the baseline is stale for the manifest
  (`manifest_sha256`) or a category regresses past the tolerance.
- `update_baseline.sh` is manual. An improvement is only protected once someone reruns it.
- `nightly.py` is written but MASON does not register `[schedule.horizon-nightly]` (cause unknown).

## Step 0: measure before building anything

Run a full uncached eval (`corpus-eval --no-cache`), then a cached one, and record wall time and sample count.
`results.json` does not record timing today; add wall time per sample first. Everything below is only worth
building if the full run is too slow, or the baseline keeps going stale.

Also get the nightly registered (or decide to run it another way), so that a few nightly runs exist to measure.

## Option A: two tiers (build only if full runs are too slow)

A task's own test step scores the dev split, or a fixed stratified subset (one sample per camera and kind). The
whole corpus, holdout included, is scored when the change lands and in the nightly.

- Gain: detector-iteration tasks stop paying for the full corpus every round.
- Cost: a regression visible only on holdout or on samples outside the subset is found at landing, not during the
  task. The subset must be defined and kept representative. It weakens what a green task means, so it needs the
  owner's approval.
- Subset choice: draw it from the clusters the nightly already reports.

## Option B: ratchet the baseline

When a change improves an aggregate by more than the tolerance, the baseline is remade so the gain cannot be
given back unnoticed.

- Cost: a lucky or noisy improvement becomes the floor and later legitimate trade-offs fail. An automatic
  remake commits a data file nobody reviewed. It needs a tolerance upward as well as downward.
- Preferred variant: the nightly proposes the ratchet as a MASON task the owner approves, rather than landing it
  unattended.

## Recommendation

Do neither at first. After a few nightly runs with the cache: if a full run is acceptable, add only the ratchet,
in the approve-first variant. If full runs are too slow, add the tiers.

Do not tune on holdout, whichever is built: it stays aggregate-only, read once per release.

## Other loose ends

- Land the manifest and a remade baseline for sample `db1b59c098de683b`. The owner's local commit `381c9b914`
  changed the manifest only, is not on origin, and left the baseline stale.
- The drain's desktop notification has not been tested live. Launched from masond it may not be able to show
  one. `horizon_corpus/README.md` documents the `terminal-notifier` command to try by hand.
- The review page needs `review.py` in the main checkout, so run `git merge --ff-only origin/develop` there
  before clicking a notification.

## Filing

When this is picked up: explore the code, settle the approach, and file through MASON
(`file-tickets` skill, `mason task add`, with an `## Acceptance criteria` section). This is pipeline and
test tooling, so no translation and no Kotlin twin.
