# horizon_corpus

Tooling around star's horizon corpus (`/mammoth/star_horizon_test_data`, or `STAR_HORIZON_CORPUS`; see the
`README.md` there). Only the owner's Mac reads the corpus, so a missing root is a failure, never a skip.

| File | What it does |
|---|---|
| `gate.sh` | MASON suite `test-horizon-corpus`: evaluates every split, judged against `baseline.json` (docs/stages/s1425.md) |
| `update_baseline.sh` | rewrites `baseline.json` |
| `run_eval.sh <out> [split]` | builds `horizon_test_bench` and runs `corpus-eval` (default split `all`) |
| `nightly.py` | the nightly run below (docs/stages/s1458.md) |
| `tests/` | `python3 -m unittest discover horizon_corpus/tests`, MASON suite `t0-horizon-corpus-tools` |

## The nightly run

`python3 horizon_corpus/nightly.py`:

1. Files one task, "Land horizon corpus additions: <ids>", for folders under `corpus/{stationary,moving}/` that
   the checkout's `horizon_test_bench/corpus/manifest.json` does not list. It is queued, not proposed.
2. Skips the eval when there is no new corpus folder and nothing that selects the gate (the manifest, the bench,
   `horizon_corpus/`, star's horizon code) changed since the last successful run.
3. Otherwise runs `corpus-eval --split dev` at the tip and writes `report.md`, `results.json`, `summary.md` and
   `overlays/` into `<corpus>/reports/<YYYY-MM-DD>/`. A second run on one day replaces them.
4. Clusters the dev samples that miss their target by precision, failure mode and tag:

   | Precision | Misses when | Failure mode |
   |---|---|---|
   | exact | mean column error > 1% of the height, or p95 > 3% | `line-too-high` / `line-too-low` by the sign of the mean error; `local-spikes` when only p95 is over |
   | approximate | `sky_miss` > 2% | `sky-miss` |
   | approximate | `ground_leak` > 2% | `ground-leak` |

   Unreviewed samples are in the summary but form no cluster. Holdout samples are never evaluated.
5. Proposes (`--proposed`) tasks for the two largest clusters that have no open task: most samples first, then
   the larger error. Nothing runs until `mason task approve <id>`.

State, in `<corpus>/reports/`:

- `filed.json`: cluster key (and `landing`) to MASON task number. A task is open until it is landed or canceled,
  so a cluster whose proposal you rejected or canceled may be proposed again. To keep a cluster quiet, leave its
  task proposed or deferred instead.
- `state.json`: the commit and corpus folders of the last successful eval. Delete it to force an eval.

A failure (no corpus root, an unreadable state file, a failing `mason` call, build or eval) prints
`HORIZON-NIGHTLY-ERROR <why>` and exits non-zero, leaving `state.json` as it was.

`MASON_BIN` (default `~/.config/mason/bin/mason`) and `MASON_PROJECT` (default `star`) choose where tasks go.
MASON sets `MASON_BASE_SHA` and `MASON_LAST_SUCCESS_SHA`. Running it by hand files real tasks.

## Scheduling it

The owner adds this to `~/.config/mason/projects/star.toml`:

```toml
[schedule.horizon-nightly]
kind = "command"
command = "python3 horizon_corpus/nightly.py"
at = "02:00"
when_quiet = "30m"
needs = ["exclusive"]
timeout = "4h" # a fresh release build, then the eval; the default is 1h
```

then runs `mason project reload --project star`.
