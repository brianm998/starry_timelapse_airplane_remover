# 1431 — apt retries in the other workflows

Task #1449.

The choice of script for these seven steps, and their paths filters, are superseded by
[1432](1432-apt-retry-in-other-workflows.md).

- Every workflow that ran apt directly now calls `.github/scripts/apt-install.sh` (from #1448), with
  `--no-install-recommends` and the packages it had. One retry policy, no copies in the YAML.
- gherkin.yml keeps `scripts/ci/apt-install-retry.sh` (from #1447): it already retries and its own tests pin it.
  The two scripts are not merged here.
- wgpu.yml and ffmpeg-gpu.yml filter on `paths`, so the script is added to their push and pull_request lists; a
  change to it then runs them. pr-gate.yml has no filter, cli.yml's `paths-ignore` does not cover the script,
  opencv.yml and ffmpeg.yml are only called by other workflows, and removal-measure.yml is manual.
