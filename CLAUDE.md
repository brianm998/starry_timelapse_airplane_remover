# star

## Localization

Every user-visible string lives in the catalogue in
`StarCore/Sources/StarCore/Resources/Localizations/` (see `i18n/README.md`).

**English text in a non-English table is not OK.** `en.json` is the only file that may hold
English. Whenever you add or change a key, write a real translation into *every* other
`<code>.json` in the same change — never copy the English value in as a placeholder, and never
leave a new key to be translated "later". At runtime a missing key falls back to English
silently, and a value identical to English looks like a translation to every test, so nobody
will notice but the user who reads that language.

- Translate prose, labels, help text and errors into the table's own language and script.
- Reuse the terminology that table already uses for *frame*, *horizon*, *alignment*,
  *homography*, *neighbor*, etc., so the app reads consistently.
- Keep placeholders (`{0}`, `{1}`) and `\n` breaks; reordering placeholders is fine, adding or
  dropping one is not.
- The only values that may match English are ones that genuinely are the same in that language:
  the product name `star`, international acronyms and format names (GPU, CPU, JPEG, TIFF, fps),
  and pure-placeholder/punctuation strings.
  The `ui.<camelcase>` debug feature names (`ui.maxbrightness`, …) are identifiers and stay
  as they are.
- Check with `i18n/check.py` before finishing. Its "same as English" count per language sits at
  roughly 40 (the exceptions above); if it rises, look at what you added.

`horizon_review/` is the owner's own review tool, not part of star: it is English only, so its strings
don't go in the catalogue (owner decision 2026-12-28).

## Swift and Kotlin clients change together

The macOS gui (`gui/`, SwiftUI) and the desktop client (`star-desktop/`, Kotlin/Compose) are two
front ends to the same program. A user-facing change to one — a screen's wording, layout,
colours, buttons, estimates, dialogs — is made to the other in the same change, with the same
behaviour and the same catalogue keys, and each side's tests updated. Don't ship one and leave
the other "for later"; if a platform genuinely cannot do something, say so in the change.

`horizon_review/` is macOS only and has no Kotlin twin: it is the owner's review tool, not part of star (owner decision 2026-12-28).

- **Horizon Review tasks run side by side**: put a new view, model or section in a file of its own under `horizon_review/Sources/HorizonReviewKit/`. In `Views.swift`, `AppController.swift` and `HorizonReviewScene.swift` add only the line that calls it, next to the part it belongs to and never at the end of a list; the same goes for `README.md`.

## No pull requests for internal work

We don't use PRs for our own changes. PRs are only for work coming in from other people. Normal work is
merged straight into `develop`, and the automated testing (the pipeline's checks and CI) is what makes sure
nothing broke: don't open a PR to get a change reviewed or checked first, and don't wait for one.

## The development pipeline

MASON runs star's pipeline (`.mason/`: the definition, prompts, scripts and landing). `.mason/` is developer tooling, not part
of star. The localization rule and "Swift and Kotlin clients change together" above are about star's product code and do
not apply to it: don't translate it and don't build a Kotlin twin. The old pipeline (`pipeline/`) is retired
(docs/decisions/2031-*.md).

- **Heavy jobs queue in masond**, MASON's daemon, the one arbiter of this Mac: every `swift build|test`, `xcodebuild`, `gradlew`
  and star run goes through `mason run --needs <class> -- <cmd>`. Classes: build → `compile`, test → `test-suite`; star runs,
  UI, Gherkin and unrecognised commands → `--exclusive`. From a person's session the job ranks as a person's, under a MASON
  task as that task. If masond cannot be reached the job waits and alerts after 10 minutes; it never runs unqueued.
  MASON's own suites (`.mason/mason.toml`) ask for the machine's classes directly and are not wrapped in `mason run`.
  `.claude/settings.json` registers `mason hook bash`, which wraps commands for interactive sessions automatically
  (class by command, a refusal for UI tests). star's own part, the signed-`xcodebuild` rewrite, is
  `.mason/scripts/sign-gui-builds.py` (the `[hook.bash] rewrite` setting of `.mason/mason.toml`, commented out there until
  MASON's definition parser knows the table).
- **Tests never wake this Mac's display or appear on it.** The mac gui's XCUITest runs (`starUITests`) drive the real mouse and
  keyboard and wake the display, so they do not run here: the hook and `mason run` refuse them, and a task's UI checks
  are left to GitHub. `test:gui` (`-only-testing:starTests`) still runs here, unseen: `StarMain` hosts it in a
  background-only app with no windows. Never wrap anything in `caffeinate -d -u`: `-u` turns a sleeping display on.
- **A hung heavy job is MASON's to stop.** masond watches every `mason run` child tree (SIGCONT after 10 silent
  minutes, kill after 15: `cont_after_s`/`kill_after_s` in the project file). To see what is stuck, use `mason task show`
  and `mason resources`.
- **To stop all automated testing at once: `mason pause --mode all`** (`mason resume` lets go). MASON's tasks, the daemon
  and wrapped session commands wait. It does not stop a run already going: kill that first.
- **Nothing is pushed to `develop` outside the pipeline.** To land a finished branch, `mason task submit <branch>`: MASON
  merges it with the other ready work, runs the suites, has CI check the union and fast-forwards `develop`. Don't push
  to `develop` yourself, don't land with `--no-checks`, and no PRs. A workflow fix MASON cannot change from a task branch
  (MASON runs the base branch's copy of `.github/workflows/`) is filed as a task for the owner.
- **Model sessions are limited by MASON**: the count is `mason resources limit llm:claude N`.
- **MASON files develop-red tickets.** `[watch.ci]` in `.mason/mason.toml` watches the CI of `develop`
  (gate `pr-gate`); Gherkin is watched too, and its long reds (about 3 h after a red nightly)
  are filed as tasks, at most 2 open, after which they are filed as proposed.
- Before `file_proposal`, read the code on `origin/develop`, not your branch, and do not file what develop has already fixed.
- `mason check --explain` says which builds and tests a change needs; `mason check` runs them.
- **File every new star ticket in MASON.** The file-tickets skill files through MASON. The owner approves the task list in
  conversation first. Then file each task with
  `~/.config/mason/bin/mason task add "<title>" --project star --body-file <file>`, adding `--after <task ids>` for
  tasks that must land first. `mason help filing` is the reference. MASON's configuration is `.mason/` (pipeline
  tooling: no translation, no Kotlin twin).
- **Every ticket you file is already a plan**, so MASON skips exploring: the agent filing the ticket *is* the
  exploration agent. Open the files you name, settle the approach, and write into the body the files to change, how,
  and an `## Acceptance criteria` section (the body template in `.claude/skills/file-tickets/SKILL.md`). Pass
  `--explored` once the plan is settled. Without it, MASON's clarity check explores any body that
  names a file not yet on the base branch, unless that file is marked `(new)`. A guessed plan is worse than none:
  leave the flag off when you haven't explored the code.

## This machine cannot run the GPU median merge

The GPU version of the median merge logic (`Config.useGPUForMerge`, the Metal merge path) crashes
this Mac roughly 60% of the time or more. It can get through part of a run, then the window
service is locked out and stops responding, and the machine has to be recovered.

**Whenever a test (or any star run) is executed on this machine, ALWAYS use the CPU version of the
median merge logic**: set `STAR_USE_GPU_FOR_MERGE=0` in the environment (also `false`, `no`,
`off`). `ImageAligner` and `Config` honour it for every caller, whatever `config.json` or a test's own
setup says (`GPUCapability.mergeForcedOff`); the default is otherwise on only where the GPU shares memory with the CPU.
(`~/.star.userprefs.json` is the gui's own preferences and does not do this; the cli ignores it.) Don't run GPU merge
tests or GPU-vs-CPU comparisons here; leave those to CI or another machine.

- A coverage or measurement run that a task's plan names (scripts/ci/coverage.sh, the per-test coverage generator) may run once on this Mac, queued through `mason run --exclusive` with `MASON_REMOTE_SHIM=off` set for that command only, CPU merge only; do not ask. Ordinary test runs still go through run_check.

## Building and testing in a worktree

- **A wedged test run** sits at ~0 CPU in `DVTLocalComputer primaryInstrumentsServer` (waiting on
  testmanagerd). `xcodebuild-signed.sh` supervises test runs: after `STAR_XCODEBUILD_HANG_AFTER_S`
  (default 600) with under `STAR_XCODEBUILD_HANG_CPU_S` (default 10) CPU seconds it kills its own
  xcodebuild, prints `HUNG: instruments server` and exits 75. `HANG_AFTER_S=0` disables it. It also
  warns about other test runs and a SIGSTOPped Star.app. Recovery is the owner's: stop the stray
  xcodebuild, `kill -CONT` or quit Star.app, restart testmanagerd.
- **Link the gitignored artifacts first**: run `.mason/scripts/link-artifacts.sh` in the worktree
  (OpenCV, StarDecisionTrees, `gui/videos`, `external_binaries/bin`). Without them, builds fail with
  errors that look like code breakage: `'opencv2/core.hpp' file not found`, `Unable to find module
  dependency: 'StarDecisionTrees'`, or a late `lstat(.../gui/videos/...)` / `lstat(.../ffmpeg)` after
  every Swift file has already compiled. `gui/videos` is the one link `git status` shows (the
  `.gitignore` entry has a trailing slash), so don't commit it.
- **gui**: `.mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star
  -configuration Debug -derivedDataPath .build/gui-dd build` (tests: `... -only-testing:starTests/<Class>
  test`). Never `CODE_SIGNING_ALLOWED=NO`: an unsigned test host is a new TCC identity every build, so
  the removable-volume prompt comes back and blocks the run. Always `-scheme star`, never `-target Star`:
  the target skips the scheme's package graph and fails with `Unable to find module dependency:
  'logging'`, and it leaves `build/` dirs behind. Leave out `-destination`. The app module is `Star`
  (`@testable import Star`).
- **cli**: build with SwiftPM (`cd cli && swift build`). `cli/release.sh` builds the released macOS
  cli the same way, once per architecture.
- **async XCTest**: `XCTAssertEqual(await x, y)` doesn't compile (the arguments are non-async
  autoclosures). Put each `await` in a local first.
- Before `submit_change` on a horizon-detection change (CombinedHorizonDetector, TemporalHorizonDetector, HorizonSpikeGuard), run `run_check` on `test-StarCore` with tests `["Horizon"]`, then `test-horizon-corpus`, and fix every red: four tasks (#1595, #1596, #1617, #1629) came back from the test step on exactly these.
- **A suite killed with "stalled: no output or CPU for N min"** at different points of a build or test launch, with no compiler or test error, is this Mac (heat-shed hold, a `/Volumes/sp` disk stall, a SIGSTOPped process), not your change: recommend a retry from `test` with no code change and file no new ticket (MASON #1961 owns it).
- **A suite red with no failing test and no compiler `error:` line** (it hit the runner's time limit while still compiling, or every test passed but the results file is missing) is the runner, not the code: change nothing, say so in the submission, and run the test step again. Only a named failing test or a compiler `error:` line is yours to fix.
- **A suite with "no result (infrastructure): stopped at the memory limit"** is not a test failure: change no code for it; merge `origin/develop` if it holds a fix for the limit, resubmit, and name the suite and the process in the submission.
- **A suite red caused by where it ran, not by your diff** (a node missing an environment resource such as the `/mammoth` corpus, a pasteboard server or a signing identity; or a test that is also red on develop on Apple silicon, e.g. the AKAZE GPU pyramid test, MASON #2046): do not change code for it. In your note, name the suite, the node and the missing thing (or "red on develop"), and ask for a retry from `test` on a node or GitHub runner that has it, or for a quarantine of the base-red test. Do not recommend running it on the coordinator Mac.

## Adding or removing a `Config` property

One property lives in seven places, and only the last is caught by a compiler:

1. `StarCore/.../Config.swift`: the declaration **and** its `decodeIfPresent` line in the
   hand-written `init(from:)`.
2. `StarCore/.../ArtifactInputs.swift`: stage input records, including comments naming settings
   they leave out.
3. `gui/star/`: `ImageSequenceViewModel` (property and its assignment in the config init),
   `FocusedField` (text fields only), `ProcessingSettingsView` (view, state flag,
   `addSpacer`/show-all/hide-all, grid row).
4. `daemon/Sources/stard/Mapping.swift`: two lines (Config→proto, proto→Config).
5. Both `star.proto` copies (`daemon/proto/`, `star-desktop/proto/`), byte-identical apart from the
   `option java_*` lines. Retire a field with `reserved <n>;` plus a comment. Then run
   `daemon/regen-proto.sh`.
6. The Kotlin `ProcessingSettingsDialog.kt` row (plus its `FIELD_HELP` entry).
7. The `ui.` (and `setting_help.`) keys in all 22 catalogues.

A new cli flag also goes in `ConfigOverrides` and `ConfigOverridesTests.everyFlag`. To prove the
change, run all four: `cd StarCore && swift build && swift test --filter ConfigRoundTrip`,
`cd daemon && swift build`, the gui build above, and
`cd star-desktop && ./gradlew checkProtoSync compileKotlin`.

## Adding a `StarWarning.Kind`

A new `StarWarning.Kind`: in the exhaustive `case` lists of StarWarning.swift and RunMarker.swift, and in StarWarningsTests.swift, put it on a line of its own next to the kind it relates to, never on a shared line or at the end of the list; tasks that edit the same line conflict in every batch.

## Editing the localization tables

The tables are in append order, not sorted. Don't use `i18n/check.py --install`: it re-sorts and
rewrites all 22 files. Load each table with `json.load`, add or delete keys, and write it back with
`json.dumps(t, indent=2, ensure_ascii=False) + "\n"`, which round-trips byte for byte. Then run
`python3 i18n/check.py` (read-only).

## Measuring performance

On this machine a single end-to-end run proves nothing: two identical 20-frame runs took 321 s and
413 s, because other apps hold tens of GB resident and swap is full. Time the function itself, in
one process, min-of-K, on real frames, and check a run's peak compressor size before trusting its
wall clock (above ~10 GB, the run is an artifact). Output equivalence still needs a full run.

When a mutation survives a header-only kernel harness, check the include order first: the scratch
copy of the header has to come first on `-I`, otherwise the real header wins and every mutation
passes.

The OpenCV 4.12.0 source is in the main checkout at `opencv/opencv/` (worktrees don't have it).
Read `modules/imgproc/src/imgwarp.cpp` and friends before you guess at a rounding rule.
