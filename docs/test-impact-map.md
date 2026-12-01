# Test impact map

Which test classes execute which source lines, for each of five suites, so that a change can run only the tests that
run its changed lines. MASON does not read the maps yet.

## Generating

```
pipeline/bin/starpipe heavy -- python3 scripts/ci/test_impact_map.py generate                 # all five
pipeline/bin/starpipe heavy -- python3 scripts/ci/test_impact_map.py generate daemon desktop  # some of them
```

Maps are written to `.build/test-impact/` (`--out DIR` moves them). Each suite is built once with coverage, then every
test class runs on its own. Options: `--only CLASS` (repeatable; the map then holds those classes only),
`--workers N` (SwiftPM classes run at once, default 4), `--timeout S` (one Swift class, default 1800) and `--publish`.

The CPU median merge is forced. The gui runs `starTests` only, through `.mason/scripts/gui-tests.sh`, off screen.
Queue the script once: it queues nothing itself, and a queue wrapper inside another waits for ever. Classes that the
machine class of a suite protects (timing and memory tests) share the machine with their neighbours here as they do in
the suites, except `MemoryMonitorTests` and `BackgroundExtractionSessionTests`, which run alone.

| Map | Classes | A class runs as | Coverage |
|---|---|---|---|
| `test-StarCore.json` | XCTest classes of `StarCoreTests` | its own `xcrun xctest` | llvm-cov |
| `test-cli.json` | XCTest classes of `starTests` (not `GherkinTests`) | its own `xcrun xctest` | llvm-cov |
| `test-daemon.json` | XCTest classes of `StarDaemonTests` | its own `xcrun xctest`; a `stard` it starts counts too | llvm-cov |
| `test-gui.json` | the `starTests` classes `narrow_split` finds | its own app launch, one at a time | llvm-cov |
| `test-desktop.json` | classes of `src/test/kotlin` with a `@Test` | its own test JVM | JaCoCo |

The desktop run's test results and reports go under `<out>/raw/desktop/results/`, never into `star-desktop/build/test-results`:
Gradle runs the classes that failed last time first, and a class that fails on its own would then run first, and could
fail, in the next ordinary `test` of that checkout.

Every map keeps all of the repository's own sources the suite executed: `StarCore/Sources`, `StarCpp/Sources`,
`logging/Sources`, `cli/Sources`, `daemon/Sources`, `gui/star` and `star-desktop/src/main/kotlin`. Tests, `*.pb.swift`
and `sqlite3.c` are left out. So a StarCore line can be listed in the daemon's map as well as in StarCore's.

## Format

One minified JSON file per suite.

```json
{"schema":1,"suite":"test-cli","commit":"<full hash>","generated":"2026-12-01T11:00:00Z",
 "seconds":{"build":0,"run":0,"export":0},
 "classes":["ConfigLoadTests","ConfigOverridesTests"],
 "incomplete":[],
 "sets":[[0,1],[1],[]],
 "files":{"cli/Sources/star/StarCli.swift":[[10,12,0],[13,13,2],[20,24,1]]}}
```

| Key | Meaning |
|---|---|
| `commit` | the commit measured; `+changes` follows it if the checkout was not clean |
| `seconds` | wall time: building, running the classes, exporting their coverage |
| `classes` | the classes that were run, named as the suite's `narrow_each` takes them: short XCTest names, Kotlin fully qualified names |
| `incomplete` | classes that failed, timed out, ran nothing or left no (whole) profile; whatever they did record is in the map |
| `sets` | distinct sets of classes, as indexes into `classes`; an empty one means "run by no class" |
| `files` | repo-relative path to `[first, last, set]` ranges of lines, ascending; both ends are included |

A line inside a range is instrumented. A line in no range is unknown: not code, not compiled into this suite, or
added since. Ranges never join across such a gap.

## Rules for a consumer

A map can only ever justify leaving a test out; whenever it cannot, fall back.

1. Line numbers are those of `commit`. Look up a diff's **old** side, against a map of that diff's base (or one where
   the file has not changed since `commit`).
2. Always select every class in `incomplete`, and every test class the map does not list (added since, or one the
   generator does not know).
3. A changed file not in `files`, a changed line in no range, added lines, a changed test or build file, or a map that
   is missing, stale or of an unknown `schema`: use the name-based narrowing (`narrow_*`) or the whole suite.
4. A line whose set is empty is run by no test of that suite.
5. Coverage sees what ran in the test process and in instrumented processes that exited normally. A killed `stard`
   leaves no profile, and a test that reads a source file or a data file as text (`NoHardCodedStringsTests`) covers
   nothing of it. Keep each suite's `narrow_smoke` classes and `narrow_never` paths.

`query` follows the same distinctions:

```
python3 scripts/ci/test_impact_map.py query [--map-dir DIR] FILE:LINE
```

It prints a line per map: the classes, `instrumented, executed by no class`, or `unknown`, and the classes to select
anyway. Exit status 0 if some map knows the line, 1 if none does, 2 if there is no readable map.

## Failures

A suite whose build fails, whose classes give no coverage at all, or more than half of whose classes are incomplete
writes no map (its old one in the output directory is removed first). The other suites still run, and the exit status
is 1. A few incomplete classes do not fail a suite: they are listed, and always selected.

## Publishing and the schedule

`--publish` copies each map that was made, atomically, to `$STAR_TEST_IMPACT_DIR`, by default
`~/.config/mason/test-impact/star/`, which outlives the schedule's temporary worktree. A suite that failed keeps its
earlier file there. `--publish` is refused with `--only`.

The maps are refreshed nightly, not by the landing batch: running every class on its own is long and must not hold
landing back. The owner adds this to `~/.config/mason/projects/star.toml`:

```toml
[schedule.test-impact]
kind = "command"
command = "python3 scripts/ci/test_impact_map.py generate --publish"
at = "03:00"
when_quiet = "30m"
needs = ["exclusive"]
timeout = "6h" # five instrumented builds, then every class on its own; see "Cost"
```

then runs `mason project reload --project star`.

## Cost

Measured on 2026-12-01 on this Mac (iMacPro1,1, Intel, 18 cores): one `generate` of all five suites at commit
`3ebc878a6`, with the default 4 workers, queued through `starpipe heavy`. StarCore, the daemon and the gui started
with no build directory; the cli and the desktop client had one from earlier checks, so their build times are
incremental.

| Suite | Build | Run | Export | Total | Classes (incomplete) | Source files | Map size |
|---|---|---|---|---|---|---|---|
| `test-StarCore` | 96 s | 294 s | 22 s | 412 s | 154 (6) | 208 | 189 KB |
| `test-cli` | 11 s | 2 s | 1 s | 14 s | 8 (0) | 210 | 48 KB |
| `test-daemon` | 224 s | 125 s | 8 s | 357 s | 40 (1) | 232 | 199 KB |
| `test-gui` | 107 s | 63 s | 50 s | 220 s | 72 (0) | 329 | 157 KB |
| `test-desktop` | 14 s | 306 s | 79 s | 399 s | 164 (9) | 172 | 68 KB |
| All | 452 s | 790 s | 160 s | 1402 s | 438 (16) | | 662 KB |

About 23 minutes of work, plus the wait in the queue. The schedule starts from a new worktree, where every build is
from scratch (the cli's and the desktop client's have not been measured that way). The `timeout` is generous because
the machine is shared and runs vary widely. The gui's derived data
under `<out>/raw/gui-dd` took 1.3 GB.

The incomplete classes of that run, which a consumer always selects:

- ran but executed no line of the kept sources (tests that read sources or data as text, measurements and
  reproductions that skip themselves, and the desktop interop test, whose cases do nothing without a fixture): StarCore's six, the daemon's
  `RealSequenceRunTests`, and eight in the desktop client;
- failed: the desktop client's `ui.sequence.FullResolutionTest`
  (`zoomingInWithFullResolutionOnRequestsTheFullSizeImage`: "no full-size image was requested").

## Sample answers

`query` against the maps of that run, one line in each target (the "always select" lines are left out):

| Line | Map | Answer |
|---|---|---|
| `StarCore/Sources/StarCore/AudioSidecar.swift:73` | `test-StarCore` | `AudioSidecarTests VideoConvertTests` |
| | `test-daemon` | `ExportVideoAudioTests` |
| | `test-cli`, `test-gui` | instrumented, executed by no class |
| `cli/Sources/star/StarCli.swift:1075` | `test-cli` | `RunCleanupAfterRunTests` |
| `daemon/Sources/stard/Mapping.swift:76` | `test-daemon` | `BackgroundExtractionSessionTests HorizonRefinementSessionTests SessionCloseTests` |
| `gui/star/HorizonPaintState.swift:209` | `test-gui` | `HorizonPaintStateFailureTests HorizonPaintStateTests` |
| `star-desktop/src/main/kotlin/com/star/desktop/domain/ClickRules.kt:24` | `test-desktop` | `com.star.desktop.domain.ClickRulesTest com.star.desktop.domain.ClickRulesVectorTest` |

Every other map answered `unknown` for each of the last four lines.
