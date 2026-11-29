#!/usr/bin/env bash
# s1448 exit check for task #1458: StarCore and stard ask path questions through PathStrings.swift (NSString traps on
# one-character paths on Linux), and no gate step excuses a failed StarCore run. No build, no network.
set -euo pipefail
cd "$(dirname "$0")/../.."

helper=StarCore/Sources/StarCore/PathStrings.swift
test -f "$helper" || { echo "FAIL: $helper is missing"; exit 1; }
bad='NSString[?)]*\??\.(lastPathComponent|deletingLastPathComponent|pathExtension|deletingPathExtension)'
if grep -rnE "$bad" StarCore/Sources daemon/Sources cli/Sources | grep -v "^$helper:" | grep -vE ':[0-9]+:[[:space:]]*//'; then
  echo "FAIL: use the String path properties of $helper"; exit 1
fi
if grep -q 'Report StarCore test failures' .github/workflows/pr-gate.yml; then
  echo "FAIL: pr-gate.yml still only warns about StarCore failures"; exit 1
fi
scripts/exit/s1439.sh
echo "s1448 OK"
