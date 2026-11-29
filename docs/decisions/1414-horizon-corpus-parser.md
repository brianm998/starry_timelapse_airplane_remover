# 1414 — how parser:horizon-corpus finds its inputs and judges them

- **The results path is absolute, and the baseline is found from it.** Task #1407 proposed `MASON_WORKTREE` or the
  working directory, but MASON's plugin host starts the program in the approved copy of the extension with no such
  variable, and `parser.parse` gets only the text. Rejected: a fixed worktree path, which breaks on every task.
- **The baseline mirrors `results.json`** plus one `tolerances` table by metric, so a baseline is made from a run
  without reshaping it. Rejected: tolerances per category or sample, until one is needed.
- **Direction is fixed in the parser**, from `CorpusScoring.swift`; `signed_mean_pct` is judged by distance from
  zero. An unknown metric is an error, so a new one cannot pass unjudged.
- **No cases for tags, and none for entries only the baseline has.** Tags overlap the categories; MASON judges the
  names the run reports.
- **Category names carry the split**, because dev and holdout share category keys.
- **New samples pass but still count in their category's mean**, so adding hard samples can fail a category until
  the baseline is refreshed.
