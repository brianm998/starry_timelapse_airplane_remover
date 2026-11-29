# 1429 — pr-gate test steps run with pipefail

- **Cause.** A step with no `shell:` runs under `bash -e {0}`, without pipefail, so `swift test ... | tee` passed
  whatever the tests did. Only a build failure was caught, by the "at least one test ran" check.
- **Per step.** Each such step sets `shell: bash`, as `wgpu.yml` does. Rejected: `defaults.run.shell` on the job,
  which changes every other step and is easy to miss when a step is copied to another workflow.
- **Skip without ffmpeg.** `CancellableFFmpegTests` throw `XCTSkip` where `external_binaries/bin/ffmpeg` is
  absent, as the export end-to-end tests do. Rejected here: fetching ffmpeg in the CI job.
