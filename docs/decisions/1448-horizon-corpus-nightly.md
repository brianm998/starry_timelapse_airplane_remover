# 1448 — the nightly horizon corpus run

Date: 2026-11-29. Task #1409. Stage note: docs/stages/s1458.md.

## Decisions

- **Skip rule.** The eval is skipped only when MASON names a last successful commit, an earlier eval left
  `state.json`, no corpus folder is new since then, and `git diff` shows no path that selects the gate. Any
  doubt, including a diff that fails, evaluates.
- **What "horizon code" means** is the gate's own impact globs, copied into `nightly.py` and pinned equal by a
  test, rather than parsed from `.mason/mason.toml` (the scheduled run has only Python 3.9's standard library
  to rely on, which has no TOML reader).
- **One open task per cluster.** `reports/filed.json` on the share remembers the task of each cluster; open is
  any state but `landed` or `canceled`. It is written after each filing, so a later failure cannot file twice.
- **Proposals are not plans.** They are filed `--proposed` without `--explored`, and their headings avoid the
  words MASON's clarity check reads as an approach, so an approved one is still explored.
- **The landing task is queued**, as the owner decided earlier: it only commits manifest entries that
  `ingest accept` already wrote in the main checkout, and a new baseline.
- **Corpus text is data.** Ids and tags come from submitters, so line breaks are removed before they reach a
  task title or body.
- The eval writes locally first, because `run_eval.sh` removes its output directory, then is copied to the share.
