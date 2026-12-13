# 2334 — MASON tags star releases as release/{version}-{build}

Decision (owner, 2026-12-11): MASON starts releases. Each build is tagged `release/{version}-{build}` with a build number that only goes up. star reads the tag with `scripts/release-version.sh`, passes the number to the packagers as `STAR_BUILD_NUMBER`, and keeps package file names at `{version}`. The hand scripts that pushed `release/{version}` now refuse and point to `mason release start star`.
