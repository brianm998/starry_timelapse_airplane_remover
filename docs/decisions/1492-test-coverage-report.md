# 1492 — How coverage is measured

Task #1520.

## Decision

1. The Swift packages use `swift test --enable-code-coverage` and `llvm-cov export`. Plain `swift test` runs them, not
   the suites' class shards. The daemon runs with `--parallel --num-workers 4`, a process per test: in one process
   `FullSizeGateTests`' timed waits failed on this Mac (two runs of two).
2. The gui uses `llvm-cov` too, on the profile `.mason/scripts/gui-tests.sh` already writes. That script avoids
   `xcodebuild test`, so there is no result bundle for `xccov`. Its instrumented build has its own derived data.
3. The desktop client uses Gradle's built-in JaCoCo plugin, applied only under `-Pstar.coverage`.
4. One script, `coverage_report.py`, turns lcov and JaCoCo XML into the same lcov, JSON and Markdown, keeping each
   target's own sources. A line counts as covered if it ran at all (JaCoCo: any instruction).
5. A report with no own source file, or no covered line, is an error, so a profile that failed to load is not recorded
   as 0%.

## Consequences

Figures are per target and do not add up across them: StarCore run by a client's tests is not credited to StarCore.
