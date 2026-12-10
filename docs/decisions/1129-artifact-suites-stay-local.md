# 1129 — Artifact-dependent suites stay on this Mac

## Problem
Task #1175. On node marmot `test-StarCore` failed compiling StarCpp (`opencv2/core.hpp` file not found): a node's
slot has no OpenCV or StarDecisionTrees, which `.mason/scripts/link-artifacts.sh` links from the main checkout.

## Decision (owner)
Keep these suites local for now: `remote = false` in `.mason/mason.toml`, pinned by a test. No marmot setup.

- Linked artifacts (build and test): StarCpp, StarCore, cli, daemon, trail_tools, decision_tree_generator
  (including `test-StarCpp-qos` and `test-StarCpp-wgpu`).
- Android Studio `JAVA_HOME`: `build-desktop`, `test-desktop` (`t0-proto-sync` joined them on a node, see "Desktop suites on a node").
- Signing identity: `build-gui`, `test-gui`.

Still placeable: `t0-diff-check`, `t0-i18n`, `t0-gherkin-generated`, `test-gherkin`, `build/test-logging`,
`build/test-monitor` (no linked artifact). The uv suites are tasks #1159/#1163, and judging exit 127 on a node as an
environment failure is already proposed (task #1165, a MASON change).

Not verified on the node: JAVA_HOME and the signing identity. They name paths and keys of this Mac, so those suites
stay local without a trial.

Applies once the definition is on `develop`.

## Undoing it
Provision the node (OpenCV, StarDecisionTrees, `external_binaries/bin`, link-artifacts in slot setup), then remove
the lines and update `pipeline/tests/test_mason_toml_nodes.py`.

## Suites on GitHub (amendment, 2026-11-30, owner)

The owner's Mac was the bottleneck while GitHub's macOS runners were idle. `build-StarCore` and
`test-StarCore` now run on a `macos-15` runner through `.github/workflows/mason-run.yml`, which
selects Xcode, installs Eigen, restores (or builds) OpenCV and builds StarDecisionTrees, as
`pr-gate.yml` does. Every other suite is `remote = false`, so nothing else leaves the Mac. MASON's
nodes still lack the artifacts and must not take star's runs.

Not verified until a run has passed on a runner: that both suites are green there, and their time.
Undo: restore `remote = false` on the two suites and drop `[remote_runs]` from the project file.

## build-gui and test-gui on macos-26 (amendment, 2026-12-08, #2070)

Xcode 26.3's actool crashes in the "thinned" asset-catalog pass on a macOS 15 host (`CompileAssetCatalogVariant`
failed; the same crash `cli.yml` avoids for `macos-signed-release`), so `build-gui` and `test-gui` set
`runs_on = "macos-26"` on the suite; the other GitHub suites stay on `macos-15`. macos-26's Xcode is newer, and a
StarDecisionTrees `.swiftmodule` imports only under the compiler that built it, so `mason-run.yml` keys both
StarDecisionTrees caches on the Xcode version, not on `macos15`. Node runs are unchanged.

Amendment (2026-12-08, #2107): both caches are saved even when the run fails. Each is now an
`actions/cache/restore` step plus an `actions/cache/save` step with the same key: the release one right after its
build, the debug one after `run` under `always()`; each is skipped on a `cache-hit`. Without this a cold
macos-26 run timed out before the post step saved anything, and every later run started cold again.

## Suites on a node (amendment, 2026-12-05, owner)

The artifacts a node lacks are now provided once, outside any slot, in `/Volumes/rp/git/star-artifacts` on
marmot (arm64, read by every user): `opencv/{lib,include}` (the universal `opencv-prebuilt` release asset),
`StarDecisionTrees/{lib,include}/release/macos` (built on marmot), `wgpu/macos-universal`, and
`external_binaries/bin` (star's own arm64 ffmpeg and ffprobe, from `ffmpeg/build.sh macos-arm64`).
`link-artifacts.sh` uses that directory when the checkout's parent has no artifacts (override with
`STAR_ARTIFACTS`), and skips a link the directory lacks (`gui/videos`, `opencv2.framework`).

Two things to know when it is rebuilt:
- A `.swiftmodule` loads only in the compiler that wrote it. The copy built on the owner's Mac is unreadable to
  marmot's Xcode, so StarDecisionTrees is built on marmot (`swift build -c release -Xswiftc -O --arch arm64` in
  `StarDecisionTrees`, then copy the module and `libStarDecisionTrees.a` in) and again whenever Xcode or the
  trees change there.
- `VideoConvertTests` requires an ffmpeg whose version says `-star`; Homebrew's does not pass.

Placeable again: `build-StarCpp`, `build-cli`, `build-daemon`, `build-trail_tools`, `test-cli`, `test-daemon`,
`test-trail_tools` (with the two StarCore suites, which a node may take as well as GitHub). Each was run in a
node-like slot on marmot (a fresh checkout with no artifacts) on 2026-12-05 and passed.

Still local: `test-StarCpp` (`testGPUPyramidAgreesWithTheReferencePyramid` matched 487 of 501 keypoints, under its
490 floor, on Apple silicon), `test-StarCpp-qos` and `-wgpu`, `build/test-decision_tree_generator` and
`build/test-horizon_test_bench` (they seed SwiftPM from this Mac's cache), and everything in the Android Studio and
signing groups above.

## SwiftPM on a node (amendment, 2026-12-06, owner)

`build/test-decision_tree_generator` and `build/test-horizon_test_bench` stayed local only because
`seed-swiftpm.sh` copied their pinned SwiftPM repositories from this Mac's cache, and a node's user has none.
The two bare repositories they pin (Semaphore, swift-argument-parser) are now also in
`/Volumes/rp/git/star-artifacts/swiftpm/repositories` on marmot, and `seed-swiftpm.sh` looks there (or under
`STAR_ARTIFACTS`) for a pin the user's own cache lacks; the user's cache still wins. When a pin changes, copy
the new bare repository there from `~/Library/Caches/org.swift.swiftpm/repositories` (`chmod -R a+rX`).

`t0-pipeline-static` and `test-pipeline` were local because a node had no `uv`. marmot has it in
`/opt/homebrew/bin`, which is on a node job's PATH, so they now declare `needs = ["uv"]` instead of
`remote = false`. A GitHub runner is not checked for needs, so `mason-run.yml` runs `brew install uv` when the
run's command uses it.

Each of the six suites was run on marmot on 2026-12-06 in a node-like slot (a fresh checkout, a `HOME` with no
SwiftPM cache, the node job PATH) and passed: the bench build in 29 s and its 71 tests in 98 s, the generator in
28 s and 7 s, `test-pipeline` in about 6 min, `t0-pipeline-static` in 5 s.

Not verified: the six suites on a GitHub runner, where nothing is seeded and SwiftPM must fetch the pins with
`--skip-update` (https is allowed there), and the `uv` install step. Undo: restore `remote = false` on the six
suites and update `pipeline/tests/test_mason_toml_nodes.py`.

Still local: `test-StarCpp`, `test-StarCpp-qos` and `-wgpu`, and the Android Studio and signing groups.

## Suites with no artifacts (amendment, 2026-12-06, owner)

The owner's Mac was held for heat for hours while these waited on it. `t0-i18n`, `t0-gherkin-generated`,
`t0-horizon-corpus-tools`, `build-logging`, `test-logging`, `build-monitor` and `test-monitor` drop `remote = false`:
they link no artifact, their packages have no remote dependency (pinned by a test), and they need only `swift` or
`python3`. Each passed on marmot from a copy of develop on 2026-12-06 (68 logging tests, 89 monitor tests, 110
corpus-tool tests; marmot's `python3` is 3.9).

Staying local: `t0-diff-check` (it compares with `origin/develop`, which a GitHub runner's one-commit checkout does
not have) and `test-gherkin` (the machine to itself and many GB).

Not verified: a run of these as the node's own job user, and a run on a GitHub runner. Undo: restore the
`remote = false` lines and take the names out of `PLAIN` in `pipeline/tests/test_mason_toml_nodes.py`.

## Desktop suites on a node (amendment, 2026-12-06, owner)

`build-desktop` and `test-desktop` stayed local because their commands named Android Studio's JDK on this Mac.
marmot has Android Studio too, but its JetBrains runtime is a JDK 25 (this Mac's is 21.0.9), and star-desktop is
written for 21 (`jvmTarget` 21, `setup-java` 21 in CI). A node job already gets `JAVA_HOME` = Homebrew's
`openjdk@21` (21.0.12.1), and the node's user has its own `~/.gradle` with the 8.11 distribution.

`.mason/scripts/desktop-java-home.sh` now prints a JDK 21 home (Android Studio's if it is 21, else the job's
`JAVA_HOME`, Homebrew's `openjdk@21`, or `java_home -v 21`), and both suites' commands (and `test-desktop`'s narrow
command) use it instead of the hard-coded path. They declare `needs = ["env:JAVA_HOME"]` so only a node whose jobs
have a JDK is sent them, and have no `runs_on`, like the other node suites. They keep `uses = { gradle = 1 }`.

`t0-proto-sync` (same gradle, `checkProtoSync`) first kept the path and stayed local, but MASON dispatched it to marmot
anyway, where the JBR is JDK 25 and Gradle 8.11/Kotlin 2.1 reject it (task #2015). It now uses the helper and
`needs = ["env:JAVA_HOME"]` like the others and is node-capable. `build-gui` and `test-gui` (signing identity) stay local.

Proven on marmot as the owner's user, in a node-like environment (cleared env, node job PATH, `JAVA_HOME` as the
node sets it, a `HOME` with an empty gradle cache): `build-desktop` in 2 min 5 s (cold gradle home, wrapper download included), `test-desktop` 947 tests, 0 failures, 0 skipped, in 19 s on top of that build (the 700 floor holds). Not proven: a run as the
node's own job user, and a run on a GitHub runner (the helper falls back to `java_home -v 21`, which macOS runners
have, but `needs` is not checked there). Undo: restore `remote = false` and the Android Studio path, and take the
names out of `DESKTOP` in `pipeline/tests/test_mason_toml_nodes.py`.

## test-StarCpp, build-gui and test-gui tried on a node (2026-12-06, no change)

The owner asked to move these off the owner's Mac. Each was run on marmot as the owner's user in a node-like
environment (cleared env, node job PATH, `MASON_NODE=1`, a `HOME` with no keychain identity). None moves.

- `test-StarCpp`: 261 tests in 96 s, one failure, `testGPUPyramidAgreesWithTheReferencePyramid` (487 of 501
  keypoints, floor 490). On this Mac the test skips (no supported GPU); Apple silicon runs it, so a GitHub arm64
  runner may fail it too. Moving it needs the test or the GPU pyramid changed, which is not a placement change.
- `build-gui`: builds ad hoc on marmot in 35 s, once the artifacts directory also has the Debug StarDecisionTrees
  (`lib` and `include` under `debug/macos`, from `StarDecisionTrees/build_debug_lib.sh`) and `gui/videos` (a
  folder resource of about 700 MB of sample videos). `gui/videos` is gitignored and never on a GitHub runner, and
  MASON has no per-suite way to say "a node, not GitHub", so a favor-remote placement could send it there and
  fail. It stays local until the owner chooses to provision the videos and decides what GitHub should do.
- `test-gui`: 524 tests, 521 pass, 3 fail in a session with no Aqua login (`PostProcessingRenderPromptLayoutTests`
  two, `WarningAlertTests.testTheStoppedRunSheetStacksRestartNowAboveOK` one: no buttons found in an off-screen
  SwiftUI dialog), which is what a node job's session is. Run in the owner's Aqua session the test host stopped
  at 0% CPU before printing anything, as if waiting for the removable-volume approval that an ad-hoc build cannot
  keep (`/Volumes/rp` is a USB volume); it was stopped.

Ad-hoc signing on a node would be a small change (`xcodebuild-signed.sh` and `check-gui-signing.sh` choosing
`-` when no Apple Development identity exists and `MASON_NODE=1`), and worked for the build.

## test-gui leaves the owner's Mac (amendment, 2026-12-07, owner)

`test-gui` no longer has `remote = false`. What it needed that git does not hold is now made by the suite or left out:

- The Debug `StarDecisionTrees` (`lib` and `include` under `debug/macos`): `.mason/scripts/ensure-decision-trees-debug.sh`
  builds it from the in-repo package with `build_debug_lib.sh` (host architecture) when it is missing or older than the
  package sources. A copy that came in through a `link-artifacts.sh` symlink is used as it is. When a build is needed
  the symlinked `lib` and `include` directories become real ones (their entries still linked), so nothing is written
  into the main checkout or a node's artifacts directory; `link-artifacts.sh` leaves such a directory alone.
  `mason-run.yml` caches `debug/macos` between runs, keyed on the package sources.
- `gui/videos/...-star.mp4`, `external_binaries/bin/ffmpeg` and `ffprobe` are bundled by the app, but no starTests
  test reads them. `gui-tests.sh` passes `EXCLUDED_SOURCE_FILE_NAMES` for whichever of the three files is missing, so
  the Debug test build leaves it out and still bundles it when present. Release builds are untouched and still fail
  without them.
- Signing: `xcodebuild-signed.sh` signs ad hoc when no Apple Development identity is usable (none installed, or its
  keychain locked, as in a bare ssh session). Where one is usable it is used, as before.
- Three tests (`PostProcessingRenderPromptLayoutTests` x2, `WarningAlertTests.testTheStoppedRunSheetStacksRestartNowAboveOK`)
  find no buttons in a SwiftUI dialog hosted in a process with no usable Aqua login. They now skip there
  (`OffDisplayWindow.skipUnlessSwiftUIButtonsAreHosted`) instead of failing.

OpenCV and the wgpu library still come from outside git (the runner's OpenCV cache, a node's artifacts directory).
