#!/usr/bin/env bash
# s2163 exit check for task #1755: relay tests (incl. help logs and retention), proto copies agree, Help.ListLogs is wired. No network.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
bash scripts/exit/s1422.sh
diff <(grep -v '^option java_' daemon/proto/star.proto) <(grep -v '^option java_' star-desktop/proto/star.proto) \
  || { echo "FAIL: star.proto copies differ"; exit 1; }
grep -q '"Help.ListLogs"' daemon/Sources/stard/Dispatcher.swift || { echo "FAIL: Help.ListLogs not registered"; exit 1; }
grep -q '"Help.ListLogs"' star-desktop/src/main/kotlin/com/star/desktop/engine/StarClient.kt || { echo "FAIL: no Kotlin wrapper"; exit 1; }
test -s StarCore/Sources/StarCore/HelpLogAttachment.swift
echo "s2163 OK"
