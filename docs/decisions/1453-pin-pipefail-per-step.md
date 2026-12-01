# 1453 — pipefail is set per step and pinned by a test

Task #1463.

- **Per step.** Each step that pipes `swift test` into `tee` sets `shell: bash`, which GitHub runs as
  `bash --noprofile --norc -eo pipefail {0}`. A step with no shell runs as `bash -e {0}` and takes tee's status.
  Rejected: workflow or job `defaults.run.shell`, which changes the shell of every other step, and is lost without
  a sign when a step is copied to a job or workflow that lacks it.
- **gherkin.yml left alone.** Its test steps are outside this task, and the new test does not read it.
- **Read as text.** The pipeline has no YAML dependency. The test lists the exact steps it must match, so a
  detector that stops matching cannot pass with nothing to check.
- **No exceptions.** The Linux StarCore step ran without pipefail while its process crashed; #1458 fixed the crash,
  so no step is excused. This supersedes what decision 1435 says about the test steps and the crash.
