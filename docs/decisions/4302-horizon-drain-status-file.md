# 4302: the horizon drain's status file

An error is commented once on its issue and later passes exit 0, so a schedule that named a missing bench failed
unseen. Each pass now writes `<corpus>/reports/drain-status.json` (format in `horizon_corpus/README.md`, `schema` 1) for
the review app to read.

- `errors` holds every failure of the pass, repeated ones too. Issue comments and exit codes are unchanged.
- A submission reported as bad is skipped by later passes and so is not listed by them.
- A missing or non-executable `STAR_HORIZON_BENCH` is logged and ignored: building is slow, but nothing gets stuck.
