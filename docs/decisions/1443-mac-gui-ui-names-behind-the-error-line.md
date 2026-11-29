# 1443: mac gui ui red: the failed test names sit before the excerpt can see them

Run 46282234287 (`Gherkin/mac gui (macos-15) · ui`, commit 249483244) is red. The ticket's excerpt names no failed test.
It is a size-capped tail ending at the evidence step's `##[error]` line, and holds only the end of one huge xcresult
`failureText` (an `app.debugDescription` dump from some "did not appear / not clickable / not shown" `RunnerError`).
That `::error::` was the evidence step's first command, so everything the step printed after it was never seen, the
xcodebuild step's `FAILED UI TESTS` line (decision 1118) was far earlier in the log, and the untrimmed xcresult dump
filled the space in between.

Decision, in the `mac-gui` job of `gherkin.yml` only:

- The evidence step prints its evidence first (the old header is now a plain line), then the output of
  `gherkin/summarize-xctest-failures.sh`, and ends with its one `::error::` line, carrying the summary's last line
  (`FAILED UI TESTS (N): ...`, or `NO LOG: ...`).
- Everything the step prints before that line goes through `sed`, which rewrites `::error` and `##[error]`:
  `gui-prove.txt` holds the prove script's `::error::` lines, and replaying them would raise further annotations ahead
  of the names.
- The xcresult summary step cuts each line to 400 characters.

The xcodebuild step's `EXIT` trap is unchanged. CI tooling only: no localization and no Kotlin change.

**The red UI features are not identified and not fixed**, so the shard is expected to stay red. The cause could not be
identified offline, 249483244 is a CI-only apt merge, and no product fix was guessed.

Next step: read the names in the next red ticket, or in the `gherkin-gui-shard-ui-xcresult` artifact, then fix those
features.
