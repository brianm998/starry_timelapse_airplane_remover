# 1423 — Apt retries in the Linux installer jobs

- **Cause.** `Linux installer (.deb)` went red because neither Ubuntu mirror could be reached for
  `libeigen3-dev` (`Connection failed`, apt exit 100). Nothing in the code was broken, but the job ran
  `apt-get update` and `install` only once.
- **Retry.** Three tries with a growing pause, as the apt step in `gherkin.yml` does, plus apt's own
  `Acquire::Retries`. `update` is part of each try. No `--fix-missing`, which would hide a missing package.
  Rejected: switching mirrors, or caching the packages.
- **One script, two jobs.** `linux-package` and `linux-e2e` in `kotlin-client.yml`. The `.deb` is still
  installed with recommends, as a user would. Other workflows are left as they are.
