# 4236 — The update check ignores the build number

Decision (task #4528): release tags are `release/{version}-{build}` (2334). The update check accepts the build number and drops it: only the version is compared, so a user on 1.0.1 is not offered another build of 1.0.1. Any other suffix (`-rc1`) is still not a version.
