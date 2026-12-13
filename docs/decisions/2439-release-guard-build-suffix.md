# 2439 — release-guard strips a numeric build from the tag

- MASON tags `release/<version>-<build>`; the guard compared the whole string to version.pl and refused it.
- `scripts/release-version.sh` does not exist on develop, so the guard uses a regex (`(.+?)(?:-(\d+))?`) in Python.
- Only an all-digit suffix is a build; pre-releases like `-rc1` stay in the version.
- The follow-up workflow task must keep any release-version rule in step with this regex.
