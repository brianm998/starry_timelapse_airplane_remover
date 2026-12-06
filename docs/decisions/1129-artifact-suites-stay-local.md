# 1129 — Artifact-dependent suites stay on this Mac

## Problem
Task #1175. On node marmot `test-StarCore` failed compiling StarCpp (`opencv2/core.hpp` file not found): a node's
slot has no OpenCV or StarDecisionTrees, which `.mason/scripts/link-artifacts.sh` links from the main checkout.

## Decision (owner)
Keep these suites local for now: `remote = false` in `.mason/mason.toml`, pinned by a test. No marmot setup.

- Linked artifacts (build and test): StarCpp, StarCore, cli, daemon, trail_tools, decision_tree_generator
  (including `test-StarCpp-qos` and `test-StarCpp-wgpu`).
- Android Studio `JAVA_HOME`: `t0-proto-sync`, `build-desktop`, `test-desktop`.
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
