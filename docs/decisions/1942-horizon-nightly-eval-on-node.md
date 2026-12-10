# 1942 — Horizon nightly: eval on a node, filing on the coordinator

Task #2134, stage docs/stages/s2167.md.

Decision: split `nightly.py` into `eval` and `file`, joined only by the share. The eval ends by writing `eval.complete.json`
(atomic, last, removed first on a rerun); `file` ignores any report folder without a valid marker and its files, and
records the processed eval (date, `completed_at`) in `state.json`, so each eval is filed once.

Why: the coordinator only coordinates, so it cannot build; a node has no mason daemon and no main checkout, which the
filing needs. Alternatives rejected: running the whole script on a node with a mason client (no coordinator there);
a queue of tasks in a file the coordinator reads (the marker is enough).

Consequence: the eval's "unchanged" skip reads `state.json`, which now moves only when `file` has run.
