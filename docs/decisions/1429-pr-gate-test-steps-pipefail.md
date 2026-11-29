# 1429 — pr-gate test steps run with pipefail

- **Cause.** A step with no `shell:` runs under `bash -e {0}`, without pipefail, so `swift test ... | tee` passed
  whatever the tests did. Only a build failure was caught, by the "at least one test ran" check.
- **Per step.** Each such step sets `shell: bash`, as `wgpu.yml` does. Rejected: `defaults.run.shell` on the job,
  which changes every other step and is easy to miss when a step is copied to another workflow.
- **Skip without ffmpeg.** `CancellableFFmpegTests` throw `XCTSkip` where `external_binaries/bin/ffmpeg` is
  absent, as the export end-to-end tests do. Rejected here: fetching ffmpeg in the CI job.
- **Linux StarCore stays unguarded for now.** Turned on, it made batch #1012 red: the test process exits with
  signal 4 inside libFoundation. The log excerpt names no test and there is no Linux machine here, so the cause is
  not fixed. That one step keeps the default shell, and a following step raises a warning with the failing lines.
  A filed follow-up fixes the crash and adds `shell: bash`. Rejected: guessing at a fix, and skipping tests blind.
