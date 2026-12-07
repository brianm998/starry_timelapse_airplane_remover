#!/usr/bin/env bash
# s1702 exit check for task #1743: the proto copies agree and the Help RPCs are registered.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
diff <(grep -v '^option java_' daemon/proto/star.proto) <(grep -v '^option java_' star-desktop/proto/star.proto) \
  || { echo "FAIL: star.proto copies differ"; exit 1; }
for m in Help.GetSystemReport Help.Submit; do
  grep -q "\"$m\"" daemon/Sources/stard/Dispatcher.swift || { echo "FAIL: $m not registered"; exit 1; }
  grep -q "\"$m\"" star-desktop/src/main/kotlin/com/star/desktop/engine/StarClient.kt || { echo "FAIL: $m has no Kotlin wrapper"; exit 1; }
done
echo "s1702 OK"
