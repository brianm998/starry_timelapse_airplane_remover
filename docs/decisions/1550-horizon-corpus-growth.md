# 1550 — The horizon corpus as it grows

What the review path does, and what a growing corpus asks of the gate (the open part is marked).

## Built (2026-12-02)

- **Notification.** A drain pass that downloads submissions runs `terminal-notifier`; a click runs
  `review.py --open`, which starts the page if needed and opens the browser. One notification per pass, saying
  only how many (nothing a submitter wrote). It is a nicety: a failure is logged and the pass goes on.
  Replaced (docs/stages/s4902.md): the drain's notification and the page are gone; the Horizon Review app
  (`horizon_review/README.md`) announces new submissions and is where they are reviewed.
- **Accept does not touch the main checkout.** `ingest accept` writes into a scratch copy of origin/develop's
  manifest; the entry is kept in `<corpus>/reports/landing/<id>.entry.json`; one queued MASON task lands manifest
  and baseline together. Why a task and not a push from review.py: the baseline has to be remade from the exact
  manifest (decision 1415) by `update_baseline.sh`, a full exclusive eval, and the landing then runs the test
  step and CI like any change. Pushing only the manifest would turn `test-horizon-corpus` red ("stale baseline")
  until someone remade the baseline.
- **Found while looking:** the hand-committed manifest (local `381c9b914`) makes the baseline stale: its
  `manifest_sha256` is the old file's. Land it with a baseline, never alone.

## Existing code against a growing corpus (open)

- **Every accepted sample is a new baseline row.** The first score of a new sample, good or bad, becomes the
  number later changes may not worsen (0.5 points for a dev sample's mean error). A sample the detector fails on
  is then pinned as "failing at x"; the nightly cluster proposals (dev only) are the only thing that goes after
  it. That is the intended ratchet, but nobody looks at the first score. **Suggestion:** the landing task's
  report names the new sample's first score and whether it is above the miss thresholds nightly.py uses, so a bad
  one is seen when it lands rather than when a cluster forms.
- **The split is per scene group and permanent.** A new group goes to holdout when holdout is under a fifth of
  the groups. The sample landed on 2026-12-02 went to holdout, which has one sample: holdout reports aggregates
  only, and one sample's aggregate is that sample. Holdout means little until it has about ten groups.
- **Cost grows with samples times frames.** A stationary sample is scored on up to 48 extra frames; the whole
  `--split all` run is repeated by every task whose diff selects `test-horizon-corpus` (anything under
  `horizon_test_bench/`, `horizon_corpus/` or a `*Horizon*` file in StarCore/StarCpp), on this Mac, exclusive.
  Before the cache, all of it reran for a one-line change. Not measured here (no timing is recorded
  in `results.json`); recording the wall time per sample is the first step.

## New code against a growing corpus (open)

- **Cache by what a score depends on (built, `EvalCache.swift`).** A sample's score depends on its inputs (sha256s in the manifest) and the
  detector code. Key results by (sample sha, detector code fingerprint, eval version): a new sample then costs
  only itself, and a detector change reruns everything, which is correct. As built: the key hashes the cache
  version, the input mode, the sample's manifest entry plus the size and mtime of every file it names, and a code
  fingerprint (git tree hashes of `StarCore/Sources`, `StarCpp`, `StarDecisionTrees`, `horizon_test_bench/Sources`
  and the two Package.swift files, plus any uncommitted change to them). Outside a git checkout the cache is off.
  Entries live in `~/Library/Caches/star-horizon-eval` (`--cache-dir`, `--no-cache`); runs with `--masks-dir` or
  `--dump-masks` never use it. `run_eval.sh` clears its output directory but not the cache.
- **Two tiers for a task.** The task's own test step could score the dev split only, or a fixed stratified subset
  (one sample per camera and kind), and leave the whole corpus to the nightly and to landing. A detector change
  would be judged on all of it before it lands, not on every round of every task.
- **Ratchet the baseline when scores improve.** `update_baseline.sh` is manual today, so an improvement is only
  protected when someone reruns it. A change that improves an aggregate by more than the tolerance could remake the
  baseline in the same landing.
- **Do not tune on holdout.** With few samples there is a pull to look at holdout. Keep it aggregate-only (as
  corpus-eval already enforces) and read it once per release, not per change.

## Not decided

Which tier to build first. The cache is built; the two tiers and the ratchet
change what the gate means and need the owner's say.
