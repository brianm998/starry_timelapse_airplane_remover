# 4640 — Our Mac proves a full Gherkin run's macOS features with a commit status

Task #4895. Owner (2026-12-31): use our own Macs, not GitHub's, except for releases.

## Decision
When GitHub never gives a macOS job of the full run a runner, `gherkin/mac_local.py` runs the macOS features on marmot
over ssh and posts the commit status `gherkin-mac-local`. The run's `mac-proof` job reads it, and the macOS jobs are
skipped. See gherkin/README.md, "Proving the macOS features on our own Mac".

## Why not a self-hosted runner
The repository is public: a self-hosted runner can be made to run code from a fork's pull request, and it would hold
a logged-in session of one of our Macs that drives the mouse. A status is data only: marmot runs a commit already on
`develop`, asked for by the coordinator, and GitHub never reaches into our network.

## Who can post one
Anyone with push access to the repository can post a status with any context. `mac-proof` therefore counts only the
newest `gherkin-mac-local` status of the commit, and only a `success` whose creator is `github.repository_owner`. Only a
full run dispatched on `develop` reads it; a smoke, subset or branch run never does. Someone who can change the
workflows on `develop` could bypass the tests anyway.

## Consequences
- A release's Gherkin check (release_guard 4a) is unchanged: the run itself ends green on the tested commit.
- `ffmpeg-macos` and `opencv-macos` are skipped too, since they can need a macOS runner.
- A job dropped on Linux or Windows is rerun with the failed jobs as before; `mac-proof` is rerun once only macOS jobs
  are left.
