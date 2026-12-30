#!/usr/bin/env bash
# s4599 exit check for task #4657: every Windows "Install Swift modulemaps" workflow step copies the module maps
# under their Swift 6.4 names. Reads the workflow files only; it cannot show that a Windows build passes.
set -euo pipefail
cd "$(dirname "$0")/../.."
files=(.github/workflows/{cli,gherkin,kotlin-client,wgpu}.yml)

count() { cat "${files[@]}" | grep -cF -- "$1" || true; }

for name in ucrt.modulemap winsdk_um.modulemap winsdk_shared.modulemap vcruntime.modulemap vcruntime.apinotes; do
  n="$(count "src='$name'")"
  [ "$n" = 5 ] || { echo "FAIL: expected 5 copies of $name, found $n"; exit 1; }
done
for old in "src='winsdk.modulemap'" "src='visualc."; do
  n="$(count "$old")"
  [ "$n" = 0 ] || { echo "FAIL: $n entries still use $old"; exit 1; }
done
echo "s4599 OK: five steps copy the Swift 6.4 module maps"
