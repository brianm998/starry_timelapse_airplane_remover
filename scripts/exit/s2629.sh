#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# s2629 exit check for task #2464: release-guard unit tests pass and every release job needs the guard.
set -euo pipefail
cd "$(dirname "$0")/../.."
(cd .github/scripts && python3 -m unittest test_release_guard)
for j in macos-signed-release macos-testflight release-publish; do
  awk -v j="  $j:" '$0==j{f=1} f&&/needs:/{print; exit}' .github/workflows/cli.yml | grep -q release-guard || { echo "FAIL: $j"; exit 1; }
done
for j in macos-signed release-upload; do
  awk -v j="  $j:" '$0==j{f=1} f&&/needs:/{print; exit}' .github/workflows/kotlin-client.yml | grep -q release-guard || { echo "FAIL: $j"; exit 1; }
done
echo OK
