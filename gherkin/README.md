# Gherkin features

One Gherkin corpus drives the same user flow through three Star clients, each run on GitHub
Actions (`.github/workflows/gherkin.yml`; a PR runs only the smoke subset of it, see
[The smoke subset on a PR](#the-smoke-subset-on-a-pr)):

| Client | Tag | Driver | Runs |
|---|---|---|---|
| `star` cli | `@cli` | XCTest running the built `star` binary as a subprocess (`cli/Tests/GherkinTests`) | ubuntu-24.04, windows-2022, macos-15 |
| macOS gui (`Star.app`) | `@mac-gui` | XCUITest (`gui/starUITests`) | macos-15 |
| Kotlin/Compose desktop | `@desktop` | `runComposeUiTest` against a real `stard` (`star-desktop/src/gherkinTest`) | ubuntu-24.04, windows-2022, macos-15 |

The `.feature` files are **never parsed at test run time**. `star-gherkin-gen` parses them (with the Ruby
`gherkin` CLI) and writes typed Swift and Kotlin sources, which are committed, so a fresh clone builds
without Ruby. Only someone editing a `.feature`, `steps.json` or `params.json` needs it.

## Layout

```
gherkin/
  features/*.feature          THE corpus. One Feature and exactly one Scenario per file.
  steps.json                  THE step vocabulary: [{ "case": "openSequence", "text": "I open the sequence {sequence}" }, …]
  params.json                 placeholder values: { "default": {…}, "cli": {…}, "mac-gui": {…}, "desktop": {…}, "features": { "<feature>": {…} } }
  generate.sh                 runs the generator
  StarGherkin/                SwiftPM package (no StarCore dependency: no OpenCV)
    Sources/StarGherkinKernel/        Model.swift (hand-written) + Generated/*.generated.swift
    Sources/star-gherkin-gen/         the generator
```

Generated (committed, never edit; each starts with `// @generated` and a `source-hash`):

* `gherkin/StarGherkin/Sources/StarGherkinKernel/Generated/{StepAction,Features}.generated.swift`
* `cli/Tests/GherkinTests/GeneratedFeatureTests.swift`
* `gui/starUITests/GeneratedFeatureUITests.swift`
* `star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/generated/{StepAction,Features,GeneratedFeatureTests}.kt`

* `gherkin/generated/datasets-{cli,mac-gui,desktop}.txt`: the `data:` datasets each client's features need; CI
  runs `test_data/fetch.sh $(cat …)` on exactly that list.
* `gherkin/generated/features-{cli,mac-gui,desktop}.json`: the features each client runs, as a JSON array; CI deals them into
  shards (the `features` job in `gherkin.yml`: cli 4, mac-gui 3, desktop 3, round-robin with the slow video features first) and
  its matrix is (client, OS, shard). A shard job sets up and builds once (toolchain, MSVC on Windows, the validator, the trail
  verifier, stard or Star.app), fetches the union of its features' datasets and runs its features one after the other; one job per
  feature repeated all of that for every feature. The job name lists the shard's features, and each one still gets its own proof
  and its own row in the job summary (below). The `@ui` features (`uiXxx`) of the mac-gui and desktop legs are one shard of their own,
  the entry `ui`: a few clicks each, no dataset, no validator.

Hand-written runners: `cli/Tests/GherkinTests/CliFeatureRunner.swift`,
`gui/starUITests/GuiFeatureRunner.swift`,
`star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/{Model,DesktopFeatureRunner}.kt`.

## Installing the parser (only to regenerate)

```bash
gem install cucumber-gherkin      # any version; CI pins one
```

The generator looks for `$GHERKIN_BIN`, `/usr/local/bin/gherkin`, `/opt/homebrew/bin/gherkin`, each Homebrew
Ruby's gem bin directory, then `PATH`. It runs `--help` on each and uses the first that actually launches
(system Ruby's gherkin 9.0.0 is present on an Apple-silicon Mac but its protobuf is x86_64-only and never
loads). It passes `--format=ndjson` only when `--help` mentions `--format`; cucumber-gherkin ≥ ~20 dropped
the flag. gherkin 9.0.0 and cucumber-gherkin 42.0.1 were checked to produce byte-identical output.
When none of them works, `generate.sh` installs cucumber-gherkin 42.0.1 into `~/.cache/star-gherkin-ruby` with
the first Ruby 3 `gem` it finds and sets `$GHERKIN_BIN` (MASON's GitHub legs have Ruby but no parser).

## Adding a feature

1. Create `gherkin/features/<lowerCamelName>.feature`. The basename must be lowerCamelCase and the
   `Feature:` line must carry its own `@<lowerCamelName>` tag plus a tag per client that should run it
   (`@cli`, `@mac-gui`, `@desktop`). A client without its tag gets no test method, deliberately.
2. One Scenario only. There is no state reset between scenarios, so a second one would inherit the first one's
   state. `Background`, `Scenario Outline` and `Rule` are rejected.
3. Every step must match a `steps.json` entry **exactly**: no regexes, no Cucumber expressions.
   `{placeholders}` stay literal in the file; the runner supplies their values (below).
4. `gherkin/generate.sh`, then commit the generated files.

A UI feature (`@ui`) is the same, with the extra rules and the inline arguments (`I click "<id>"`) in `gherkin/ui/README.md`.

**Runners differ in mechanics only.** A runner may differ from another in *how* it clicks, types and waits, never in *what the user does*. If one client needs an extra
user action to reach the same state, the feature fails on that client, and the way to say so is `gherkin/ui/known-gaps.json`, not a workaround in the runner. (The L5
workarounds that the desktop runner once had, such as a click on Render All Frames to finish auto selective frames, are gone for that reason.)

The generator fails, with file:line, on an unknown step, a placeholder with no default, a bad basename or
tag, a second scenario, or an unsupported construct. It deletes and rewrites every generated location each
run, so a deleted feature leaves no orphan test behind.

## The eight scenario features

Each combines horizon / camera motion / input type / clean method / output video, and every one runs on all three clients.

| feature | horizon | camera | input | clean | output video | dataset |
|---|---|---|---|---|---|---|
| `autoSkyOnlyTiff16` | no | static | 16-bit TIFF | auto | no | `a7sii_10_sky_tiff16` |
| `autoHorizonJpeg` | yes | static | JPEG | auto | no | `a7sii_10` |
| `autoHorizonVideo` | yes | static | video (`frame_format`, default `tiff16`) | auto | no | `a7sii_10_h264` |
| `autoHorizonVideoBackground` | yes | static | the same video, extracted in the background while it is processed | auto | no | `a7sii_10_h264` |
| `videoBackgroundIdentical` (cli only) | yes | static | the same, and then the video again extracted first | auto | no | `a7sii_10_h264` |
| `autoHorizonTiff16` | yes | static | 16-bit TIFF | auto | no | `a7sii_10_16bit` |
| `autoMovingTiff16` | yes | moving | 16-bit TIFF | auto | no | `moving_a7iv_1_aurora_tiff16` |
| `selectiveHorizonTiff16` | yes | static | 16-bit TIFF | selective | no | `a7sii_10_16bit` |
| `autoSelectiveHorizonTiff16` | yes | static | 16-bit TIFF | auto selective | no | `a7sii_10_16bit` |
| `autoHorizonJpegVideoOut` | yes | static | JPEG | auto | yes | `a7sii_10` |

Clean method names: *auto* is `-c automatic` / `.automatic(false)`; *selective* is `-c selective` / `.selective`;
*auto selective* is `-c automatic:true` / `.automatic(true)` ("Selective Auto Clean").

### Step vocabulary and the ordering rule

Setting steps: `the frames have a horizon` / `…have no horizon`, `the camera is static` / `…is moving`,
`the clean method is automatic` / `…selective` / `…auto selective`. Open steps: `I open the sequence {sequence}`,
`I import the video {video} as {frame_format} frames`. Then `I process every frame`, optionally
`I render the output video`, and the validation steps (`the run used the requested settings`, `every input frame has a
processed output frame`, `the output frames keep the input's format, size and bit depth`, `the output frames were
processed in automatic | selective | auto selective mode`, `the output video has one frame per output frame`,
`Star reported no problems`).

**Ordering rule, enforced by the generator:** exactly one horizon, one camera and one clean-method step, and exactly one
open or import step, with every setting step *before* the open step (with file:line when violated). Runners record the
settings and apply them when the sequence opens, which is when the GUIs ask. The runners also read the whole feature
first: a feature with `I render the output video` makes the cli pass `--render-video` and the GUIs answer Yes to the
pre-processing render prompt.

### Per-feature params

`params.json` has a `features` section keyed by feature name. A `{placeholder}` resolves from env
`STAR_GHERKIN_<NAME>`, then the feature's value, then the client's override, then `default`. The generator checks every
`data:` reference (including the feature ones) against `test_data/datasets.json`.

### Output validation

Every validation step is checked by one tool, never re-implemented per client: `removal_tools/` is a SwiftPM package
whose `star-output-verify` executable has a subcommand per check (`settings`, `frames`, `format`, `mode`, `video`).
Build it with `swift build -c release --package-path removal_tools`; runners find it at
`removal_tools/.build/release/star-output-verify` or `STAR_OUTPUT_VERIFY_PATH`. The `mode` thresholds live in
`removal_tools/thresholds.json`, with the measurements they were set from. `STAR_GHERKIN_REPORT_ONLY=1` makes the
`mode` checks print measurements and never fail: how thresholds are (re)measured. `STAR_GHERKIN_KEEP_SCRATCH=1` (cli)
keeps the scratch directory. The validator needs `ffprobe` (`STAR_FFMPEG_DIR`, as everywhere).

## Adding a step

1. Add `{ "case": "myStep", "text": "…" }` to `steps.json`.
2. `gherkin/generate.sh` (this adds the case to Swift `StepAction` and Kotlin `StepAction`).
3. Implement it in each client's `methodMap` that runs a feature using it: `CliFeatureRunner`,
   `GuiFeatureRunner`, `DesktopFeatureRunner`. A missing entry fails the run listing every implemented step.

## Placeholder values

A `{name}` resolves, in order, from env var `STAR_GHERKIN_<UPPER_NAME>`, the client's override in
`params.json`, then `default`. Under xcodebuild set `TEST_RUNNER_STAR_GHERKIN_<NAME>` (the prefix is
stripped). Relative paths resolve against the repo root. A value of the form `data:<name>` is a dataset from
`test_data/datasets.json`, fetched into the test-data cache by `test_data/fetch.sh <name>` (see
`test_data/README.md`: cache directory, `STAR_TEST_DATA`, how to add one). The runners only resolve it and fail
with the fetch command if it is absent. A sequence is always **copied to a fresh temp
directory** first: star derives its temp and output paths from the input directory's name, so processing a
directory in place would pick up the last run's state.

## When the full matrix runs

The full matrix takes 3-4 hours, mostly waiting for GitHub's few macOS runners, so it does **not** run on every push to the base
branch (a newer push used to cancel the older run, and on a busy day none finished). It runs:

* **Nightly, 07:00 UTC (about 23:00 Pacific)**, dispatched by the `gherkin-nightly.yml` schedule
  (`.github/scripts/gherkin_nightly_decide.py`), at most once a day. It dispatches a
  full run only when a file matching `.github/workflows/gherkin-smoke.yml`'s `on.pull_request.paths` list (the PR workflow;
  `gherkin.yml` has no PR trigger) changed since the last green full run, or when there has never been a green full run. It skips,
  and records why in the job summary, when nothing relevant changed, when a full run is already queued or running, or when the last
  full run (green or red) already tested the current tip. A run in which GitHub never gave some job a runner did not test it:
  `rerun-unacquired.yml` reruns such a run when nothing else failed, and the next nightly dispatches that commit again. A red run is filed as a task by MASON's CI watch (`[watch.ci]`).
* On a **push to `main`** (releases) and on **`workflow_dispatch`**. A pull request runs the smoke subset instead (below).

Run by hand, on the base branch:

```bash
gh workflow run gherkin-nightly.yml --ref develop -f force=true   # the nightly's decision now; force skips the change gate
gh workflow run gherkin.yml --ref develop      # a full run
gh workflow run gherkin.yml --ref develop -f features=autoHorizonJpeg,selectiveHorizonTiff16   # a subset
```

The run name says which: `Gherkin: full` or `Gherkin: <features>`. A green subset run is **not** a green full run: the nightly's
"last green full run" only counts `Gherkin: full` runs (and older push runs, which were always full).

## Proving the macOS features on our own Mac

A release needs a green `Gherkin: full` run, and GitHub's macOS runners can be missing for hours ("The job was not acquired by
Runner of type hosted"). `gherkin/mac_local.py`, run on the coordinator, then runs every macOS feature of all three clients on
one of our own Macs (marmot) at the run's commit, and the run turns green with its macOS jobs skipped. Why a commit status and
not a self-hosted runner: [decision 4640](../docs/decisions/4640-mac-proof-commit-status.md).

**What it does.** It acts on the newest full run on `develop` that is at most 48 hours old, not green, has a macOS job (in any
attempt) that never got a runner, no job that really failed, and no `gherkin-mac-local` status on its commit. It runs
`gherkin/run-mac-local.sh` on the Mac over ssh, in the clone `~/star-mac-local` there (made on first use). The script copies the
artifacts from `/Volumes/rp/git/star-artifacts` (`STAR_ARTIFACTS`), builds, and runs the three clients as `cli-macos`, `mac-gui`
and `desktop-macos` do, with the same proof scripts and quarantine set, always with the CPU median merge. All three proved: it
posts the status `success` and reruns the run's `mac-proof` job (`.github/scripts/rerun_unacquired.py`; a run still going is
rerun by its completion). A red client: it posts `failure`, and nothing turns green. Anything else posts nothing and the next
hour tries again.

**The Mac.** Never an `iMacPro1,1` (it overheats) and never the coordinator. It needs Xcode, a JDK 21, Homebrew's Eigen, UI
automation without a password (`automationmodetool`), and the logged-in user's unlocked console session with nobody at it for
30 minutes: the Mac app features drive the real mouse and keyboard. Otherwise the run ends "try later". The display is kept
awake (`caffeinate -d`) once the run has started, never woken.

**Registering the schedule** (the owner adds this to star's MASON registration on the coordinator):

```toml
[schedule.gherkin-mac-local]
kind = "command"
runs_here = true
command = "python3 gherkin/mac_local.py --repo brianm998/starry_timelapse_airplane_remover --host marmot"
every = "1h"
timeout = "5h"
```

`gh` on the coordinator must be logged in as the repository's owner: only the owner's status counts.

**By hand**, the same command as above, from a `develop` checkout on the coordinator. To run only the features, without posting
anything, on the Mac itself after the scheduled command has made the clone:
`cd ~/star-mac-local && git fetch origin <sha> && git checkout --detach <sha> && gherkin/run-mac-local.sh <sha>`.

**What proved a run.** In the run, `macOS features proved on our Mac` logs `proved=true` and the macOS jobs show as skipped. The
counts and the Mac are in the status:

```bash
gh api repos/brianm998/starry_timelapse_airplane_remover/commits/<sha>/statuses \
  --jq '.[] | select(.context == "gherkin-mac-local") | {state, description, creator: .creator.login, created_at}'
```

A commit that has the status, red or green, is not run again by the schedule. To have one run again (a red that was the Mac's
fault), dispatch a new full run after `develop` moved, or run it by hand as above and post the status yourself. The logs of a
run are in `~/star-mac-local/.test-data/mac-local` on the Mac until the next one.

## Running locally

Each runner fails (never skips) on missing setup, and refuses a feature with no steps.

Fetch the data first: `test_data/fetch.sh $(cat gherkin/generated/datasets-<client>.txt)`.

* **cli** (needs `opencv` and `StarDecisionTrees` built, as for any cli build, and the validator built). Like CI, one release compile;
  one feature is `--filter GherkinTests.GeneratedFeatureTests/test<Name>Feature`:
  ```bash
  swift build -c release --package-path removal_tools
  swift test -c release -Xswiftc -enable-testing --disable-swift-testing --package-path cli --filter GherkinTests
  ```
  (`-enable-testing` because the cli's other test target is `@testable import star`; `--disable-swift-testing` because the second Swift Testing pass starts `star`'s own `@main`, which rejects `-c release` and exits 1.) It runs the `star` beside the
  test bundle; a debug `swift test` works too but takes ~20 minutes on the 19-frame sequence. `STAR_CLI_PATH`
  overrides the binary.
* **desktop** (needs a `stard`: `cd daemon && swift build -c release`):
  ```bash
  cd star-desktop && ./gradlew gherkinTest -Pstar.stard.path=$PWD/../daemon/.build/release/stard --tests '*autoHorizonJpegFeature'
  ```
  (also needs the validator built, as above).
  Offscreen (`java.awt.headless=true`); no Xvfb. Not part of `./gradlew test`.
* **mac gui** (needs `gui/videos/*.mp4`, ffmpeg in `external_binaries/bin`, and opencv/StarDecisionTrees):
  ```bash
  sudo automationmodetool enable-automationmode-without-authentication   # once per machine; hosted runners have it
  xcodebuild test -project gui/star.xcodeproj -scheme star -configuration Release ENABLE_TESTABILITY=YES -only-testing:starUITests/GeneratedFeatureUITests/testAutoHorizonJpegFeature \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
  ```
  `-configuration Release` is what CI passes (the scheme's default stays Debug for development). Use `-scheme star`, never `-target Star`, and no `-destination`. Without automation mode `xcodebuild
  test` hangs at "Timed out while enabling automation mode".

  **Scratch location, entitlements and the "access data from other apps" prompt.** The XCUITest runner (`com.star-guiUITests.xctrunner`) is
  sandboxed; `Star.app` is not. A scratch in the runner's `NSTemporaryDirectory()` (inside `~/Library/Containers/…/Data/tmp`) made the app read and
  write another app's container (input copies, `STAR_RUN_MARKER_DIR`, the `HOME` with `.star.userprefs.json`, the processed fixture), which macOS
  guards with App Data protection (TCC `kTCCServiceSystemPolicyAppData`): "“Star” would like to access data from other apps". Pipeline and CI builds
  are ad-hoc signed (`CODE_SIGN_IDENTITY=-`), whose code requirement is the cdhash, so it changes with every build and an Allow never persists.
  Signing alone would make the grant stick but leave the crossing, so the crossing is removed instead: the scratch is
  `/private/tmp/star-gherkin-<uid>/<run>` (`gui/starUITests/ScratchLocation.swift`; `STAR_GHERKIN_SCRATCH`, as `TEST_RUNNER_STAR_GHERKIN_SCRATCH`
  under xcodebuild, overrides the root, and a path inside a container is rejected). The runner may write there through the
  `com.apple.security.temporary-exception.files.absolute-path.read-write` entry for `/private/tmp/` in `gui/starUITests/starUITests.entitlements`
  (the `starUITests` target's `CODE_SIGN_ENTITLEMENTS`; ad-hoc builds accept it). The app's own entitlements and release signing are unchanged.
  Artifacts (`saveArtifacts`) and the gallery fallback stay in the runner's container tmp: only the runner and CI touch them, so CI's upload paths
  are unchanged. To check a run for the prompt: `log stream --predicate 'subsystem == "com.apple.TCC"'` must show no `kTCCServiceSystemPolicyAppData`
  request for `com.star`. Don't `ls` the runner's container in an interactive session: that read raises the same prompt. If the app (not the
  runner) ever still prompts, give the local builds a stable signing identity instead of `-`. Since 2026-11-13 the local
  gui builds do (`.mason/scripts/xcodebuild-signed.sh`, the `build-gui`/`test-gui` suites in `.mason/mason.toml`), because
  the worktrees on the external `/Volumes/sp` raised "“Star” would like to access files on a removable volume" on every build. CI stays ad hoc.
  Result on this Mac (2026-11-06, ad-hoc signed, GPU merge off): `log show --predicate 'subsystem == "com.apple.TCC"'` over the runs (all 61 @ui
  features once, then reruns of the processed-fixture ones, and `starTests` via `run_checks`) holds no `kTCCServiceSystemPolicyAppData` request and
  no entry naming `com.star` or the runner. The runner wrote its scratch under `/private/tmp` on every run (uiStartupDefaults and the
  processed-copy features uiDecisionsSurviveClose, uiFindOutliersInline, uiFrameModeChange pass), so the entitlement is honoured and no stable
  signing identity was needed. This was not reproduced before the change (no baseline capture), so it shows the prompt's source is gone, not that it
  once fired from there. A runner cannot make the processed fixture itself (`xcrun: error: cannot be used within an App Sandbox`): make it first
  with `gherkin/ui/make-processed-fixture.sh test_data/test_a7sii_10` (CI does) or those features fail.
  In the full pass 39 of 61 passed; 19 failed only on that fixture, and 3 others (uiAutoSelectiveEnds, which timed out after 685 s, and two that
  could not find a control) were not run against the base to see whether the change matters, so they are open.
  `ScratchLocationTests` is not selected by the pipeline's gherkin run; run it with
  `xcodebuild test -project gui/star.xcodeproj -scheme star -only-testing:starUITests/ScratchLocationTests CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`.

## The seams the tests rely on

* gui: launch arguments `-StarUITestOpenSequence <dir>` (`ViewModel.openSequenceFromUITestArgument`) opens a sequence the way
  the open panel does, and `-StarUITestOpenVideo <file>` raises the video import sheet as "Load Video" does; both suppress
  the GitHub release check, as does `-StarUITestNoReleaseCheck YES`, which the runner passes on every launch (a no-sequence start screen would otherwise
  get the new-release sheet, which blocks Cmd-comma's Preferences). Accessibility identifiers: `startup.horizon.yes/.no`, `startup.moving.static/.moving`,
  `startup.selecthorizon.no`, `startup.selectmovinghorizons.no`, `startup.removal.automatic/.autoselective/.selective/.groundalignment/.start`,
  `videoimport.format.tiff16/.tiff8/.jpeg`, `videoimport.import`, `prompt.pre.yes/.no`, `prompt.options.confirm` (the render options Yes leads to), `render.done`/`render.error`, and
  `processing.progress` whose label reads `<complete>/<total>/<running|idle>`.
* desktop: `Modifier.testTag`s with the same names for the startup prompts, the import dialog and the pre-prompt, plus
  `process.frames`, `settings.process` and `processing.progress` (same `stateDescription`). The runner does **not** use the
  `AppViewModel` auto-open hook (any `autoMode` skips the startup prompts, which is how the desktop once tested selective
  while the others tested auto): it opens through `openSequence` / `openVideo` and answers the prompts. A render is waited
  for on `AppViewModel.renderState`.

## The smoke subset on a PR

The full matrix takes about 3 hours, so it is not what a PR runs. What runs when:

| Workflow (name) | File | Runs on | The pipeline |
|---|---|---|---|
| **Gherkin smoke** | `gherkin-smoke.yml`, which calls `gherkin.yml` with `smoke: true` | every PR touching program code (without the Windows legs, and with only the mac gui leg of `smoke-macos` for macOS, when the PR touches a macOS-specific path), pushes to `develop` (with the Windows legs, no macOS leg), by hand (with both) | waits for it and blocks on it |
| **Gherkin** (the full matrix) | `gherkin.yml` | pushes to `main`, the nightly dispatch, by hand (`workflow_dispatch`, optionally `features`) | does not wait for it on a PR (it is post-merge only); the nightly reruns its failed jobs once and files the tickets (`Gherkin nightly red: …`, `Gherkin flaky: …`); the post-merge watch only updates its baseline |

`gherkin/smoke.json` is the subset, a client name to a list of feature names:

```json
{ "cli": ["autoHorizonJpeg"], "mac-gui": ["autoHorizonJpeg"], "desktop": ["autoHorizonJpeg"] }
```

Each listed feature runs on every OS its client has: cli and desktop on ubuntu, windows and macOS, the mac gui on macOS: seven jobs of
one feature each in a manual run (a push to `develop` runs no macOS leg), **except on a PR, which skips the two Windows jobs** (`cli-windows`, `desktop-windows`): they were the slowest legs of
every batch (MSVC install, the stard and validator builds), so Windows runs post-merge instead. `gherkin-smoke.yml` passes
`windows: skip` to `gherkin.yml` on a `pull_request` and `windows: run` otherwise. On the push to `develop` the Windows jobs run
(`windows: run`). A Windows-only break is therefore found on `develop` by the
post-merge watch (a ticket after two red runs), not on the PR; `workflow_dispatch` and the nightly still run every leg. `cli.yml`
("CLI Build") does the same for its `windows` job, which calls `windows.yml` (build, daemon tests, end-to-end): skipped on a PR, run on every push.

**macOS on a PR.** macOS runners are the scarce ones (queues of 40 minutes), so a PR starts a macOS job only for what is specific to
macOS. `cli-macos` and `desktop-macos` run the same feature as `cli-linux` and `desktop-linux` on code that has no macOS guards, so
they are skipped on a PR, as are pr-gate's `macos` and cli.yml's `macos` (the same `swift build` and StarCore tests as their `linux`
jobs). The mac gui leg (the XCUITest of Star.app) runs on a PR only when it touches a macOS-specific path: `gui/`,
`StarCpp/`, `wgpu/`, `ffmpeg/` or `.github/` (`.github/scripts/macos-paths.sh` is the one list; the `changes` jobs
of `gherkin-smoke.yml`, `pr-gate.yml` and `cli.yml` call it). A PR that touches such a path also runs pr-gate's `macos` and cli.yml's
`macos`. `gherkin-smoke.yml` passes `gherkin.yml` the `macos` input: `gui` (only the mac gui leg of `smoke-macos`) or `skip` on a PR, `run`
otherwise. A push to `develop` passes `skip` too: no macOS leg runs there. A macOS-only break in shared code
is therefore found by the nightly full run, which covers every leg. `autoHorizonJpeg` is the cheapest real flow (one 46 MB JPEG dataset, no video, no 16-bit, no trail verifier build). The
target is about 30 minutes on a PR; the slow part is the queue for the macOS runners, which is why a PR runs at most one macOS job (below).

**One macOS job in smoke mode.** All macOS work of a smoke run is the single job `smoke-macos` (`smoke (macos-15) · build, cli, mac gui, desktop`):
it builds the output validator, the trail verifier (if a feature needs it) and stard in place, then runs the cli, mac gui and desktop features
one after the other, so a run waits for one macOS runner instead of four (`build-macos`, `cli-macos`, `mac-gui` and `desktop-macos`, which wait
for each other and each queued separately). It is slower end to end and needs one runner to be acquired. A red leg does not skip the later ones: the run
and "prove" steps of each leg are `continue-on-error`, the legs' own "Prove the scenario ran" checks are unchanged, and the last step fails the job
if any of them failed. With `macos: gui` it runs only the mac gui leg. The full matrix (`smoke` false) keeps the separate jobs and their shards.

**Changing it:** edit `gherkin/smoke.json`. A name must be a feature of that client (a name in `generated/features-<client>.json`) and
no list may be empty; the `feature matrix` job fails with an `::error::` otherwise, so a rename cannot leave the smoke run green having
run nothing. To cover more, add a feature to a list (a `ui…` feature of mac-gui or desktop becomes its own `ui` shard and builds Star.app
or stard a second time; `removeAirplanes` also builds the trail verifier). Nothing else needs to change: the matrix and the legs are the full matrix's, and `smoke-macos` adds every shard's features to its leg.

**How the pipeline judges it:** like any workflow. A smoke job that is red on the PR and green on `develop` gets one rerun, then blocks
the landing; one that is also red on `develop` does not block. The `develop` baseline comes from the push run of the same workflow, so
smoke runs on `develop` too, and a feature newly added to the list has no baseline (so cannot block) until its first run there.

**Each chosen feature keeps its "Prove the scenario ran" step**: smoke mode only changes which features the `feature matrix` job deals
into shards; every leg's proof step (see below) is the full matrix's.

## Quarantine: known-red features that must not hide new reds

`gherkin/quarantine.json` lists, per client (`mac-gui`, `desktop`, `cli`), the features that are known to fail, each with `kind`
(`product`, `harness` or `unknown`), `reason` (the failing step and the value it saw), `ticket` (a MASON task id, or `"needed"` while
none is filed), `since`, and optionally `os` (`linux`, `windows`, `macos`; default all).

- **The rule:** a feature goes in when it failed on at least 2 of the last 10 nightly `Gherkin: full` runs on the same leg, and not
  only for a harness cause that has since been fixed. Anything else that fails turns the job red.
- **Report only:** a quarantined feature still runs. Its failure is a `::warning::` (and a "⚠ failed (quarantined)" row), not a red
  job; a pass prints `::notice::... quarantined but passed`, so a fix shows. The gui prove script accepts exactly as many failures as
  quarantined features failed, no other count.
- **Every night** `gherkin/check-quarantine.py` (the `features` job) checks the file against `generated/features-<client>.json` and prints one
  `::warning::` per `"ticket": "needed"` entry, until the ticket is filed and its id written in.
- **Entries expire.** A `"needed"` ticket is allowed for 7 days from `since`. Any entry is allowed for 30 days from `since`, or from
  `renewed` (`YYYY-MM-DD`, optional) if it has one; to keep a feature quarantined longer, set `renewed` to today. `renewed` does not
  extend the 7 days for a ticket. An expired entry fails the `quarantine expiry` job of the full run on `develop` (`--fail-expired`);
  smoke, branch and narrowed runs only warn. `--today YYYY-MM-DD` checks the file as of another day.
- `gherkin/quarantine-env.sh <client> <os>` turns the file into `STAR_GHERKIN_QUARANTINE`, which the run, summarize and prove scripts read.
  On Windows its step must come after `compnerd/gha-setup-swift`, which re-exports every env var to `GITHUB_ENV` as one line and rejects the multi-line value.
- **Removing the entry is the last step of the fix** for that feature.

Tests: `pipx run pytest -q gherkin/tests`.

## Guarding against vacuous greens

`xcodebuild -only-testing:` matching nothing exits 0 having run nothing, so each CI leg also checks the
log: `Executed N tests, with 0 failures` for xcodebuild (N is the number of features the job runs, and every one of them must
show `test<Name>Feature` passed), `test<Name>Feature` passed for swift test, and `tests="1"` / `skipped="0"` in
`build/test-results/gherkinTest/*.xml` for Gradle. A CI job runs a shard of features, so the guard checks that exactly those tests
ran and that every one of them passed. For the cli and gui `gherkin/prove-xctest-features.sh <cli|gui> <log> <feature>...` does it: it
checks every feature (not stopping at the first miss), prints an `::error::` naming each one that is not proved, and writes one pass/fail
row per feature to the job summary. The Compose runner allows one feature per Gradle run, so the desktop jobs call
`gherkin/run-desktop-features.sh`, which runs `gradlew` once per feature and applies the Gradle check to each one's XML; it runs
every feature even after a failure, keeps each one's reports under `star-desktop/build/gherkin-each/<feature>/`, and a retry of
it re-runs only the features that failed. `gherkin/summarize-desktop-features.sh` then turns its `PASSED` markers into the same
per-feature summary rows and fails the job if a feature has none.

### The stard hang watchdog (both desktop legs)

On Windows and macOS the runner sets `star.gherkin.plainArt` and `star.gherkin.plainPictures` for every feature (#1607, #1631): art and frame
pictures (main view, filmstrip cells, processing thumbnail) keep their size and test tags but draw no bitmap, because software Skia wedges in
`_nDrawPicture`. Both flags are printed in the RENDER WEDGE header. Linux sets neither.

Not every dump is a stard wedge. A dump with stard idle (`ready`, 0% CPU, waiting on stdin) and the test JVM's `AWT-EventQueue-0`
spinning in Skia `Canvas.drawPicture` while the test worker sits in `SkikoComposeUiTest.waitForIdle` is a never-idle Compose clock
(the `importVideo` case, #1563), so `importVideo` composes the dialog with `mainClock.autoAdvance = false` and hand-stepped frames. A
Maven Central 429 on the protoc download (or the Kotlin compiler classpath) fails an attempt; the desktop jobs pre-warm both with
`scripts/ci/gradle-warm-retry.sh` (`resolveDependencies`: 5 attempts, 30-120s waits; then `compileKotlin`, `compileTestKotlin` and
`compileGherkinTestKotlin` once, so a compile error is not retried), after a small writable `Cache protoc` step shared with pr-gate.

The desktop runner's `RENDER WEDGE` ends the JVM only when the event thread has sat in `_nDrawPicture` for 120 s *and* no `waitFor`
condition has run in that time (a stuck draw stops the polling; many slow draws do not, #1578). The dump is flushed and given 3 s before `halt`.

The hangs seen on the desktop legs (autoHorizonVideo on ubuntu, ticket #54; autoSkyOnlyTiff16, autoHorizonVideo and the
windows autoMovingTiff16, ticket #53) looked like a stard wedge: no log line after some frame's `findFeatures input`, not even the
governor's 30 s one. The dumps of 11-25 to 12-10 (BUG-006) show a client render wedge instead (stard idle, `AWT-EventQueue-0` in
`_nDrawPicture`); the older #53/#54 dumps are not re-read, so a real stard wedge is not ruled out. When
`STAR_HANG_WATCHDOG_SECONDS` is set (the desktop-linux and desktop-windows jobs set 360), `run-desktop-features.sh` starts
`gherkin/hang-watchdog.sh` beside the features. It watches `<scratch>/logs/stard.log` (the Kotlin client appends every stard stderr
line to it; the scratch dir is read from stard's `--scratch` argument), and when that has not grown for that long it prints, once and
then once more half that interval later (at 6 and 9 minutes, both before the 10 minute stall), a `::group::stard hang watchdog: dump N ...` into the job log. On Linux: `ps`, per-thread CPU, the file
descriptors, each stard thread's kernel stack, a gdb backtrace of every thread, the tail of `stard.log` and a `jstack` of every JVM
(the Gradle test worker). On Windows (Git Bash has no `pgrep`, `/proc` or gdb): stard is found with powershell's `Win32_Process`, and
the dump is `Get-Process` rows for stard/java/gradle, a table of stard's threads (state, wait reason, CPU), the log tail and the same
`jstack`s; there are no native stacks of stard. The same text is appended to `star-desktop/build/gherkin-each/hang-watchdog.log`
(`HANG_WATCHDOG_OUT`), which the reports artifact carries, so it survives a cancelled job. It lands before the runner's 10 minute
ProgressStall (`DesktopFeatureRunner.STALL_LIMIT_MS`, which already fails a run whose progress line has not moved, long before the 50
minute process timeout) and the 25 minute attempt cut. Threads parked in `DecodedFrameStore.load` or
`FrameSource.waitUntilAvailableBlocking`, or on Windows every stard thread in `Wait`/`UserRequest`, mean pool starvation; stard blocked in `write` on fd 2 with the test JVM's stderr-reader thread
stuck means the stderr pipe. It never kills or fails anything; a missing tool is a one-line note. Run it by hand with
`gherkin/hang-watchdog.sh <quiet-seconds> [poll-seconds]`; `HANG_WATCHDOG_PGREP` changes the `pgrep` arguments that find stard (the tests use it).

### One desktop feature cannot hold the leg (tickets #415, #364)

The quiet-log watchdog never kills anything, and fires only while a stard is silent. On the Windows ui shard
`uiPainterWaitsForExtraction` (Gradle test `GeneratedFeatureTests.uiPainterWaitsForExtractionFeature`, hung on Windows once) went silent for two hours with no step timeout reached (they are checked from inside each wait, so a
blocked UI thread or a `waitForIdle` that never returns bypasses them) until the 180 minute job timeout cancelled the job, and every
feature after it never ran. Two bounds now stop that:

- **Not every RENDER WEDGE is Skia.** An EDT at 100% CPU with the test worker in `waitForIdle` at a dialog step is the location dialogs' free-space
  poll keeping the test clock from idling (#1741): the runner provides `LocalFreeSpacePollMs = FREE_SPACE_READ_ONCE`.
- **Per step, in the runner.** A @ui feature's `DesktopFeatureRunner.StepWatchdog` notes when each step starts. A step that runs past 12
  minutes (52 for a processing wait; each is the longest wait inside the step plus 2 minutes) prints `STEP HUNG: <step> after Ns` and every
  thread's stack, interrupts the test thread and, if that does not end it within 20 s, halts the test JVM, which Gradle reports as a
  failed test, so the feature fails by itself and says which step and call it was in. `STAR_GHERKIN_STEP_HANG_SECONDS` overrides the limit.
- **Per feature, in the script.** When `STAR_FEATURE_TIMEOUT_SECONDS` is set (the ui shard of the desktop-linux, desktop-windows and
  desktop-macos legs set 1200), `run-desktop-features.sh` cuts one feature's `gradlew` off after that long: `hang-watchdog.sh --dump-now`
  prints the process table and a `jstack` of every JVM (whether or not a stard is running), then the process tree is killed
  (`taskkill //T` on Windows), the feature counts as failed, and the shard goes on to the next feature. Unset, a feature runs unbounded.

## Checking airplane and satellite removal

Features that must prove trails are actually gone use `trail_tools/` (a standalone SwiftPM package: `RemovalCore`,
the pure-Swift measurements, plus the `star-removal-verify` and `star-trail-inject` executables). **Status: four
features use the verifier (below; `removeAirplanes` on all three clients, the others on the cli); the thresholds are measured except the synthetic-data ones;
the synthetic features do not exist yet**; see `plans/GHERKIN_REMOVAL_VALIDATION_PLAN_RESULT.md`.

### Labels (`labels.json`)

Shipped inside each dataset archive. One polyline per trail, per frame, in full-resolution input pixels:
`{ "id", "class": airplane|satellite|meteor|other, "points": [[x,y],…], "width", "confirmed", "note" }`, plus an optional
`sky` polygon and `complete` (true = every trail in every frame is labelled). **Only `confirmed: true` objects are
checked, and only a person sets that.** Never mark an object confirmed from Star's own output.

* `tools/label-trails/index.html` is the labelling page: open it in a browser, pick a frame directory (browsers other than
  Safari can't show TIFF, so use same-named JPEG/PNG previews), click polyline points, set class/width/note, tick confirmed,
  export. It can load an existing `labels.json`; drafts are drawn orange, confirmed green.
* Labels must be drawn independently of Star. `OutlierGroupPaintData.json` is not ground truth.

### The verifier

```
star-removal-verify --input <dir> --output <dir> --labels labels.json \
    --expect "airplane=removed,satellite=removed" [--stars] [--unchanged-outside] [--base-output <dir>] \
    --thresholds gherkin/removal-thresholds.json [--baseline gherkin/removal-baseline.json --dataset <name> --clean-method <m>] \
    --report report.json --crops <dir> [--report-only]
```

Exit 0 = pass, 1 = failure, 2 = bad input (bad label, missing frame, wrong mode for `--unchanged-outside`).

* **Trail check:** per 50 px stretch, contrast = median(on-line, ≤ width/2) − median(two background bands, width/2+8 …
  width/2+26), reported as output/input. A stretch whose input contrast is under 5σ of its background is unmeasurable;
  over 20% unmeasurable length is a *label error*, neither pass nor fail.
* **Stars (`--stars`):** peaks > 10σ over a 32 px block-median background, flux = 7×7 sum − 49 × the 17×17 median; the
  median ratio and the fraction below 0.5 are judged as a distribution, inside `sky`, ≥ 40 px from any labelled object.
* **Unchanged outside (`--unchanged-outside`):** selective + lossless input + `complete` labels only (refused otherwise).
  Every connected component of changed pixels outside the footprint is reported, with a crop.
* **Why it was left in (`--temp <star_temp dir>`):** for every failing object, reads the run's outlier data (a `star -w --keep-temp-files` run;
  `selective` and `auto selective` keep it, `automatic` does not) and says which case it is: *not detected* (no outlier group touches the trail),
  *detected but discarded as dust*, *misclassified* (every touching group decided keep, with the classifier's score), or *painting/merge problem*
  (decided remove, yet still in the output). Diagnosis only: it never changes pass or fail, is skipped when nothing failed, and an error in it is a
  note in the report. The cli runner passes it whenever the run kept its temp directory.
* **Differential (`--base-output`):** for synthetic datasets, compares with Star's output on the un-injected base.
* Whole-frame golden images and PSNR/SSIM cannot be the check: the default mode recomputes every pixel and Metal vs CPU
  differ.

### Thresholds and the baseline

`gherkin/removal-thresholds.json`: each entry is `{ "value", "measured" }`; `value: null` means unmeasured, and the
verifier refuses to enforce until it is set (use `--report-only`). Never guess one; set it from measured distributions.

`gherkin/removal-baseline.json` ratchets known failures on **real** data, one entry per (dataset, frame, object, clean
method): still failing = pass and say so; failing but not listed = regression (fail); listed but now passing = **fail**
("remove it from removal-baseline.json"). Synthetic datasets get no baseline entries.

### Synthetic datasets

`star-trail-inject --base <clean 16-bit sequence> --out <dir> [--spec spec.json]` writes `base/`, `injected/` and a
`labels.json` (`confirmed: true`, exact by construction). Seeded and deterministic; run once to build a dataset, never at
test time. Satellites sweep SNR 3-100 (a Gaussian line, FWHM 1.5-3 px, constant along its length, some continuing collinearly into the next frame),
airplanes are twin lines with strobe dots tinted red/green/white (some run off the frame edge by 15% of their length), meteors are tapered and measured only.
`lengthScale` in the spec shrinks the trails to fit a small base (0.4 for 500x400).

`trails_synth_sky500`: a 500x400 sky-only region (x=0 y=425 of `a7sii_10_crop16`: the largest region with no labelled trail in any of the 19 frames) as `base/` and `injected/`, with
15 satellites, 4 airplanes and 2 meteors. Features `syntheticSatellites` and `syntheticAirplanes` (`@cli`) run Star on both with `the frames have no horizon`, `the clean method is automatic`
(`I process the injected sequence and its base`) and check that every injected trail is removed in the differential sense: the trail's contrast in (Star's output on `injected`) minus
(Star's output on `base`) is at most `removed_max` of its input contrast, and fewer than `differential_outside_max` of the pixels outside every footprint differ from the base output by more than 6 sigma.
Measured 2026-10-26: all 19 objects removed with a worst median ratio of 0.045; 3.4-5.0% of the outside pixels differ (the two outputs differ by alignment noise even with nothing injected);
12-14 s per feature.

**Why only `automatic`:** the same data in `selective` and `auto selective` leaves every injected trail in. `--temp` says why: the trails are *detected* (outlier groups of 200-1,500 px sit on them) but the classifier
decides keep, with scores of -0.0 to -0.94. The classifier's features are fractions of the frame, so a 150-350 px trail in a 500 px frame is far outside what it was trained on; cropping to keep pixel scale does not keep
the features in distribution (the plan assumed it would). A synthetic dataset for the classifier needs frames the size of real ones. Synthetic trails also have no real airplane's
brightness profile, so this is not a measure of the classifier's recall on real trails.

### Removal features (`removeAirplanes` on all three clients, the rest cli only)

| feature | clients | clean step | dataset | what it proves |
|---|---|---|---|---|
| `removeAirplanes` | cli, mac GUI, desktop | auto (`automatic:false`) | `a7sii_10` (JPEG) | every measurable labelled airplane is removed (median stretch ratio <= `removed_max`), stars preserved |
| `autoPreservationKeepsAirplanesOutJpeg` / `...Bit16` | cli | auto selective (`automatic:true`) | `a7sii_10` / `a7sii_10_16bit` | at least `removed_fraction_min` of the measurable airplanes are removed **and** the 42 pinned objects (`gherkin/removal-pins.json`) are; regression test for `1b2cb327` |
| `selectiveRemovesOnlyTrails` | cli | selective | `a7sii_10_16bit` | the pinned objects are removed, nothing outside the labelled trails changed (<= `unchanged_outside_max_area`), stars preserved |

These features use the scenario vocabulary: horizon, camera and clean-method steps before the open step (the ordering rule above), the dataset
from the feature's own entry in `params.json`, and `the run used the requested settings`. The removal-only steps are `the labelled airplanes|satellites
are removed`, `the stars are preserved` and `nothing outside the labelled trails changed`. Each `Then` runs `star-removal-verify` (from `trail_tools/`;
`removal_tools/`'s `star-output-verify` is the other, unrelated validator) as a subprocess with `--clean-method` taken from the run's own clean step,
fails with its summary plus the report and crop paths, and refuses to pass if the report did not check every labelled object of the class (or every
pin, or every frame). Selective is judged on the pinned objects only (`--pins-only`, BUG-004), automatic:true by the fraction removed plus the pins.
Reports and crops: the cli runner writes them to `removal-reports/<feature>/` (git-ignored; `STAR_REMOVAL_REPORTS` overrides, and CI points it into the
uploaded `gherkin-artifacts`); the GUI and desktop runners write `report-removal-*` beside the run, and `saveArtifacts` copies them out like the
validator's reports (the XCUITest runner is sandboxed: it can launch the verifier and read the output, but not write into the repo, only its container and `/private/tmp/`). The runners find the
verifier at `trail_tools/.build/release/star-removal-verify` (`STAR_REMOVAL_VERIFY` overrides; the Windows cli leg sets it).

The desktop runner opens a removal feature's session at DETECTION_STRONG by seeding the remembered detection type before the view model starts (an
unset one is MILD, Star's own default and the pins' is STRONG) and fails if it did not; other features keep the client's default. CI legs build
`trail_tools` only for these four features (the `if:` list on the "trail verifier" steps of `gherkin.yml`).

Why pins: per-object verdicts differ between platforms and the fraction removed cannot tell the pre-`1b2cb327` build (0.78) from the
fixed one (0.83), so the objects every healthy run removes are pinned (derived from Star's own output, not ground truth). Why the pass
rule is the median stretch ratio, why `selective` is not judged per object, and every threshold's evidence: `gherkin/removal-thresholds.json`
and `BUGS.md`. Local run: `swift test -c release -Xswiftc -enable-testing --disable-swift-testing --package-path cli --filter GherkinTests`
after `swift build -c release --package-path trail_tools` and `test_data/fetch.sh a7sii_10 a7sii_10_16bit`.

To add one: put the dataset (with `labels.json`) in `test_data/datasets.json`, give the feature its `sequence` under `features` in `params.json`, write the
`.feature` (setting steps, open, process, removal steps), run `gherkin/generate.sh`, and add the feature name to the `if:` list of the trail-verifier steps in `gherkin.yml`.

### Measuring (Phase 4)

`.github/workflows/removal-measure.yml` (manual) measures every dataset x clean method on ubuntu-24.04 and macos-15 and publishes a table plus
artifacts; `gherkin/measure-removal.sh <os> <out>` does the same locally (`MEASURE_FILTER=<substring>` runs a subset,
`STAR_TEST_DATA` points at the dataset cache). Thresholds in `removal-thresholds.json` must come from those tables.

`gherkin/measure-classifier.sh <out-dir>` checks a classifier change against the cli removal gate before it lands (decision 2162): on one
build it runs the generated forests (`STAR_CLASSIFIER=legacy`) and the table models (unset) over the three gate cases on the CPU path
(selective on a7sii_10_16bit with pins and `--unchanged-outside`; automatic:true on a7sii_10 and a7sii_10_16bit with `--aggregate` and pins),
with the verifier options `CliFeatureRunner.swift` uses, and prints one table per arm: pins checked/failed, pass fraction, outside-trail
pixels against the 25,000 limit, verdict. If no model files ship (or the cli was built without them) the table arm says "not measured".
Needs the release cli, `star-removal-verify` and `test_data/fetch.sh a7sii_10 a7sii_10_16bit`; rebuild the cli after adding model files.

A red mac gui feature prints its failure: `prove-xctest-features.sh` writes the feature's first XCTest failure lines (or, when no test
started, the log's last 40 lines and crash markers) into the job log, the `::error::` annotation and the step summary, and an
`if: failure()` step prints the xcresult summary with `xcresulttool`.
The failing xcodebuild step itself ends with a summary (`gherkin/summarize-xctest-failures.sh`): each failed test with its failure line
and up to four lines of the runner's evidence (`last click:` and the like, cut to 300 characters; `after click:` and `ui state:`, cut to
600), never the accessibility tree, and on the very last line `FAILED UI TESTS (N): ...`. A failed `is not shown`, `says` or `window is
open` step writes a `ui state:` line: what the app traced about clicks, drags, sheets and the horizon painter (`UITestTrace`, written only
under `-StarUITestProbes YES`), newest first, then the windows, sheets, status counts and painter elements (`docs/decisions/1484`). MASON's CI watch does not tail that step: its
excerpt is a size-capped tail ending at the job's last `::error::` line. So the job's last step, "Failure evidence", prints its evidence
and the same summary first, and ends with its one `::error::` line, which carries the failed test names (`docs/decisions/1443`). The
xcresult summary's lines are cut to 400 characters, so an accessibility tree dump cannot crowd them out.
