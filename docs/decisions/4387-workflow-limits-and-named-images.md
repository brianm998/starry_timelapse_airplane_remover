# 4387: workflow limits and named images

Task #4058.

**Limits.** About twice a measured run, and never under what a cold dependency build needs (the StarDecisionTrees
prebuild alone is about 35 min), so most build jobs get 90 to 150 min although a warm run takes 5 to 30. Lookup and
guard jobs get 10. `mason-run.yml`'s `run` job gets 240: its step limit comes from the suite (up to 90 min), GitHub
expressions cannot add to it, and the setup before it can build the libraries. A job that calls a reusable workflow
cannot have a limit. The cold-build and release-path figures are estimates.

**Images.** `ubuntu-latest` was running `ubuntu-26.04` and `windows-latest` the Windows Server 2025 image, so
`kotlin-client.yml` names `ubuntu-26.04` and `windows-2025`. `pr-gate.yml`'s Windows desktop job names `windows-2025`.
The job names keep `ubuntu-latest` and `windows-latest` (`matrix.os` is the name, `matrix.image` the runner).
`mason-run.yml` still accepts the label `ubuntu-latest` from `.mason/mason.toml` and runs it on `ubuntu-26.04`.

**Xcode.** `26.3` on macos-15 and `26.6` on macos-26, what `latest-stable` resolved to in the logs of December 2026.
`xcode-27` jobs were already pinned to `27.2`. Raising any of them is now a commit.
