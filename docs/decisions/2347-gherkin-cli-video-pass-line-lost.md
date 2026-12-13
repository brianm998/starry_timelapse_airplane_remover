# 2347 — Gherkin/cli: a lost pass line is a warning, not a red

## Evidence
Run 49037517889, shard 4 (ubuntu): XCTest reported `Executed 4 tests, with 0 failures` and three features passed. For
`testVideoBackgroundIdenticalFeature` the `started` line is in `gherkin-cli.log`, but its STEP lines and its `passed` line are
not, while the Test Suite lines after it are. Run 48676940561 shard 4 had all of them. The test did not fail; its output was lost.

## Root cause: not proven
It looks like part of the fully buffered stdout (a pipe into tee) going missing. The exact mechanism is unknown.

## Decision
1. The runner flushes stdout (a `fflush(nil)` after every STEP line) so lines are written as they happen.
2. In cli mode the prove script accepts a started feature with no passed line only when the run reports 0 failures and nothing
   failed or skipped, and warns. gui mode and all other checks stay strict.
