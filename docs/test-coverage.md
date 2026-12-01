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
| daemon | `swift test` in `daemon` | `daemon/Sources/` without `*.pb.swift` | llvm-cov |
| gui | `starTests` (`.mason/scripts/gui-tests.sh`) | `gui/star/` | llvm-cov |
| desktop | `gradlew test` | `star-desktop/src/main/kotlin/` | JaCoCo |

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

Not measured yet.

## Duplicate and overlapping tests

Found by reading the tests (names and bodies compared across the five test trees, then the candidates read).

### Real overlap: merge

| Tests | What repeats | Proposed merge |
|---|---|---|
| `daemon/Tests/StarDaemonTests/WarningPassingConditionTests.swift:8` and `AbandonedRunReportsTests.swift:83` | The same test name and body; the second covers one more warning kind. The field-7 byte check is in both files too | Delete `WarningPassingConditionTests.swift`, keeping its "unset is false" assertion |
| `gui/starTests/OutlierColumnsTests.swift:33` and `OutlierTableTests.swift:103` | Both compare the outlier table's columns with `gherkin/ui/vectors/outlierColumns.json`, each with its own loader | One file, one loader |
| `cli/Tests/starTests/ConfigOverridesTests.swift:399` and `StarCore/Tests/StarCoreTests/DirtyCleanMethodTests.swift:212`, `ConfigRoundTripTests.swift:30` | The cli test also checks the dirty method's JSON spelling and a `config.json` round trip, both StarCore's | Keep the cli test's flag override; drop the rest |
| `cli/Tests/starTests/LastFrameTests.swift:64` and `ConfigOverridesTests.swift:490` | Two sets of helpers that read and search `StarCli.swift` | One helper file |
| `StarCore/Tests/StarCoreTests/ProcessingHeadlineTests.swift`, `star-desktop/…/domain/ProcessingHeadlineTest.kt`, and the vector tests (`gui/starTests/ProcessingHeadlineVectorsTests.swift`, `…/ProcessingHeadlineVectorsTest.kt`) | Headline cases written by hand twice and recorded a third time in `processingHeadline.json`. StarCore is checked against that file only by the gui suite | Move the vector check to StarCore's tests, add the missing durations to the file, delete the hand-written copies |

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

- daemon: EnumParityTests checks its own copies of three Mapping functions, not stard's
- Merge four sets of duplicated tests in daemon, gui and cli
- Check StarCore's processing headline against the shared vectors in StarCore, and drop the hand-copied cases
