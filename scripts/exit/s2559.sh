#!/usr/bin/env bash
# s2559 exit check for task #2527: scripts/release-version.sh, STAR_BUILD_NUMBER, tag-pushing scripts retired.
set -euo pipefail
cd "$(dirname "$0")/../.."
RV=scripts/release-version.sh
real="$(cd StarCore && perl version.pl)"
export STAR_VERSION_PL_VERSION=1.0.1
fail() { echo "FAIL: $*" >&2; exit 1; }

[ "$(bash $RV release/1.0.1-17)" = 1.0.1 ] || fail version
[ "$(bash $RV --build release/1.0.1-17)" = 17 ] || fail build
export STAR_VERSION_PL_VERSION=1.0.0
[ "$(bash $RV release/1.0.0)" = 1.0.0 ] || fail legacy version
[ -z "$(bash $RV --build release/1.0.0)" ] || fail legacy build
for bad in v1.0.1-3 release/1.0 release/1.0.1-; do
    if bash $RV "$bad" 2>/dev/null; then fail "$bad accepted"; fi
done
if bash $RV release/1.0.1-17 2>/dev/null; then fail "version mismatch accepted"; fi
unset STAR_VERSION_PL_VERSION
bash $RV "release/${real}-5" >/dev/null || fail "real version.pl rejected"

[ "$(STAR_BUILD_NUMBER=42 bash gui/appstore_release.sh --print-build-number)" = 42 ] || fail appstore
[ "$(APPSTORE_BUILD_NUMBER=7 STAR_BUILD_NUMBER=42 bash gui/appstore_release.sh --print-build-number)" = 7 ] || fail precedence

for s in release_github.sh finishRelease.sh; do
    if bash $s 2>/dev/null; then fail "$s did not exit non-zero"; fi
done
echo "s2559 ok"
