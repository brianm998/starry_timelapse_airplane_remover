# 3628: A landing runs the macOS package tests on a MASON node, not on GitHub

## Context

Half of star's landing time (31 of 62 h, 2026-12-19 to 2026-12-23) was the wait for pr-gate on `mason/ci/<batch>`,
mostly for a GitHub macOS runner.

## Decision

- On a `mason/ci/**` ref pr-gate reports `macos=false`, so `opencv-macos` and `macos` are skipped. The job summary names
  the batch.
- `test-StarCore` and `test-daemon` say `whole_later = "batch"` and are in the batch tier. `build-cli` and `build-daemon`
  are there too, for the job's "Build cli and daemon" step, and `StarCpp/**` and `logging/**` now select `test-StarCore`.
- Pull requests, develop pushes and dispatches on other branches are unchanged (this amends 3556's
  "workflow_dispatch is unchanged" for landing branches only). A skipped job is never proof, so the develop push after a
  landing runs `macos`.

## Limits

- The batch tier runs what `[impact]` selects. A change to paths mapped to nothing (StarDecisionTrees, opencv, ffmpeg,
  wgpu, `.github`) gets its macOS coverage only from the develop push.
- pr-gate never ran the daemon tests on macOS; the batch tier adds them.
- MASON reads the definition from the base branch, so the batch that lands this may skip macOS before the new tier applies.
- Which machine runs a suite is MASON's choice under the registration's `[remote_runs]`.
