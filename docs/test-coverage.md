# Test coverage

Line coverage of star's five targets, and an audit of tests that repeat each other.

## Running it

```
pipeline/bin/starpipe heavy -- scripts/ci/coverage.sh                  # all five
pipeline/bin/starpipe heavy -- scripts/ci/coverage.sh daemon desktop   # some of them
```

Output is in `.build/coverage/`: `summary.md` (totals, the files with the most uncovered lines, and source files with no
coverage entry), and for each target `<target>.lcov` and `<target>.json`. A target whose tests or export fail has no
result there, and the script exits 1. The CPU median merge is forced, and the gui runs `starTests` only, off screen.

| Target | Tests run | Sources counted | Tool |
|---|---|---|---|
| starcore | `swift test` in `StarCore` | `StarCore/Sources/` | llvm-cov |
| cli | `swift test --skip GherkinTests` in `cli` | `cli/Sources/` | llvm-cov |
| daemon | `swift test --parallel` in `daemon` (a process per test) | `daemon/Sources/` without `*.pb.swift` | llvm-cov |
| gui | `starTests` (`.mason/scripts/gui-tests.sh`) | `gui/star/` | llvm-cov |
| desktop | `gradlew test` | `star-desktop/src/main/kotlin/` | JaCoCo |

Queue the script once. A queue wrapper inside another waits for ever for the slots the outer one holds.

The first desktop run needs the JaCoCo 0.8.12 jars, which Gradle fetches from Maven Central once.

## What the numbers leave out

- A target counts only what its own tests run. StarCore code run by the cli, daemon or gui tests adds nothing to the
  starcore figure.
- The cli's `GherkinTests` run the built binary as a subprocess and are skipped, so `StarCli.swift`'s run path looks
  less covered than CI makes it.
- The gui's XCUITests (`starUITests`) and the desktop's `gherkinTest` do not run, so view bodies that only they draw
  show as uncovered.
- StarCpp (C++, Objective-C++, Metal), `logging` and the tool packages are not counted.
- Line coverage says a line ran, not that anything checked what it did. See "Tests that check less than they appear to".

## Results

Measured on 2026-12-01 on this Mac (Intel, x86_64) at `3a6362c2a`, each target run on its own
through the script. This task changes no product source and no test of star's five targets.

| Target | Source files | Lines | Covered | Percent |
|---|---:|---:|---:|---:|
| starcore | 181 | 52529 | 42376 | 80.7% |
| cli | 3 | 917 | 223 | 24.3% |
| daemon | 25 | 4750 | 2916 | 61.4% |
| gui | 84 | 21401 | 4143 | 19.4% |
| desktop | 168 | 11964 | 4575 | 38.2% |

Tests in those runs: starcore 1712 XCTests (8 skipped), cli 80, daemon 326, gui 458, desktop 869. None failed.

In one process, the daemon's `FullSizeGateTests.testACancelledWaiterNeverRuns` failed on its timed wait, which is why
the daemon runs with `--parallel`.

## Least-covered files that matter

User-facing code: view models, request handlers, the config and the cli's flags. `summary.md` has the longer list.

| Area | File | Uncovered lines | Percent covered |
|---|---|---:|---:|
| gui view models | `gui/star/ImageSequenceViewModel.swift` | 2103 of 2853 | 26.3% |
| gui view models | `gui/star/ViewModel.swift` | 372 of 563 | 33.9% |
| gui view models | `gui/star/FrameViewModel.swift` | 310 of 464 | 33.2% |
| gui view models | `gui/star/OutlierGroupViewModel.swift` | 90 of 113 | 20.4% |
| gui screens | `gui/star/ProcessingSettingsView.swift` | 2117 of 2157 | 1.9% |
| gui screens | `gui/star/HorizonPainterView.swift` | 833 of 833 | 0.0% |
| desktop view models | `ui/app/AppViewModel.kt` | 694 of 733 | 5.3% |
| desktop view models | `ui/sequence/SequenceViewModel.kt` | 328 of 628 | 47.8% |
| desktop view models | `ui/sequence/FrameViewModel.kt` | 108 of 157 | 31.2% |
| desktop engine | `engine/StarClient.kt` | 285 of 312 | 8.7% |
| desktop screens | `ui/sequence/edit/HorizonPainterView.kt` | 485 of 507 | 4.3% |
| desktop screens | `ui/dialogs/ProcessingSettingsDialog.kt` | 466 of 672 | 30.7% |
| daemon handlers | `stard/handlers/OutlierHandlers.swift` | 331 of 365 | 9.3% |
| daemon handlers | `stard/handlers/HorizonHandlers.swift` | 316 of 432 | 26.9% |
| daemon handlers | `stard/handlers/FrameHandlers.swift` | 292 of 328 | 11.0% |
| daemon handlers | `stard/handlers/ProcessingHandlers.swift` | 99 of 119 | 16.8% |
| daemon handlers | `stard/handlers/AlignmentHandlers.swift` | 83 of 83 | 0.0% |
| cli flags | `cli/Sources/star/StarCli.swift` | 551 of 724 | 23.9% |
| cli run | `cli/Sources/star/Processor.swift` | 143 of 143 | 0.0% |
| core pipeline | `StarCore/…/FrameHorizonProcessor.swift` | 1041 of 2672 | 61.0% |
| core pipeline | `StarCore/…/AlignmentValidationOp.swift` | 719 of 1243 | 42.2% |
| core pipeline | `StarCore/…/OutlierGroup.swift` | 545 of 637 | 14.4% |

Paths under desktop are relative to `star-desktop/src/main/kotlin/com/star/desktop/`, daemon ones to `daemon/Sources/`.

The config itself is well covered: `Config.swift` 91.0%, `ArtifactInputs.swift` 98.9%, the daemon's `Mapping.swift`
90.9% and the cli's `ConfigOverrides.swift` 100%. The daemon's `Dispatcher` and `SessionManager` are at 100%.

## Duplicate and overlapping tests

Found by reading the tests (names and bodies compared across the five test trees, then the candidates read).

### Real overlap: merge

| Tests | What repeats | Proposed merge |
|---|---|---|
| `daemon/Tests/StarDaemonTests/WarningPassingConditionTests.swift:8` and `AbandonedRunReportsTests.swift:83` | The same test name and body; the second covers one more warning kind. The field-7 byte check is in both files too | Delete `WarningPassingConditionTests.swift`, keeping its "unset is false" assertion |
| `gui/starTests/OutlierColumnsTests.swift:33` and `OutlierTableTests.swift:103` | Both compare the outlier table's columns with `gherkin/ui/vectors/outlierColumns.json`, each with its own loader | One file, one loader |
| `cli/Tests/starTests/ConfigOverridesTests.swift:399` and `StarCore/Tests/StarCoreTests/DirtyCleanMethodTests.swift:212`, `ConfigRoundTripTests.swift:30` | The cli test also checks the dirty method's JSON spelling and a `config.json` round trip, both StarCore's | Keep the cli test's flag override; drop the rest |
| `cli/Tests/starTests/LastFrameTests.swift:64` and `ConfigOverridesTests.swift:490` | Two sets of helpers that read and search `StarCli.swift` | One helper file |
| `StarCore/Tests/StarCoreTests/ProcessingHeadlineTests.swift`, `star-desktop/…/domain/ProcessingHeadlineTest.kt`, and the vector tests (`gui/starTests/ProcessingHeadlineVectorsTests.swift`, `…/ProcessingHeadlineVectorsTest.kt`) | Headline cases written by hand twice and recorded a third time in `processingHeadline.json`. StarCore is checked against that file only by the gui suite | Move the vector check to StarCore's tests, add the missing durations to the file, delete the hand-written copies — **Done (#1539).** |

### Tests that check less than they appear to

- `daemon/Tests/StarDaemonTests/EnumParityTests.swift`: `testDetectionTypeMappingExhaustive`,
  `testRemoveReasonVariants` and `testFrameProcessingStateKnownValues` call private copies of the mapping declared at
  the bottom of the file, not `stard`'s `Mapping`. They overlap `MappingTests.swift` in name only. The comment in
  `daemon/Package.swift`'s test target still describes these copies.

### Looks duplicated, keep

- **Client parity twins.** `gui/starTests` and `star-desktop/src/test` share file names (`SharedConstants`,
  `IdRegistry`, `NoHardCodedStrings`, `CommandTable`, `HorizonPaintState`, `HorizonSubmissionPreference`,
  `MenuBarStatus`, the art and dialog tests). Each checks a different implementation, as "Swift and Kotlin clients
  change together" requires. The cheaper form, where logic is pure, is a shared file in `gherkin/ui/vectors/` that both
  read; `HorizonPaintState`, `MenuBarStatus` and the remembered horizon count are still written out twice by hand.
- **Source-text tests in both clients** (the hard-coded string scanners and the wiring checks) scan different
  languages and different files.
- **Config tests in three packages.** `ConfigRoundTripTests` (StarCore) is JSON, `MappingTests` and
  `ExpertConfigFieldsTests` (daemon) are protobuf, `ConfigOverridesTests` and `ConfigLoadTests` (cli) are flags and
  loading. Apart from the row above, they meet only at `Config`.
- `RunMarkerGPUMergeTests` (StarCore) and `CliRunMarkerGPUMergeTests` (cli) test the reader and the writer of the
  marker's GPU field.
- `gui/starTests/ProcessingStepsTests.swift:403` and `SequenceProgressTests.swift:116` share a name but build the
  progress bar from different inputs (live counters, and files on disk).

## Follow-up tasks (filed as proposed)

Consolidation:

- #1535 daemon: EnumParityTests checks its own copies of three Mapping functions, not stard's
- #1536 Merge four sets of duplicated tests in daemon, gui and cli
- #1539 Check StarCore's processing headline against the shared vectors in StarCore, and drop the hand-copied cases

Gaps and flakiness:

- daemon: test the outlier, frame, horizon, alignment and processing request handlers
- gui and desktop: cover the main view models' actions with unit tests
- Flaky daemon test: FullSizeGateTests.testACancelledWaiterNeverRuns fails when the 80 ms holder finishes first
