#!/bin/bash
# Exit check for s4654 (task #4735): the daemon's and the cli's test targets that swiftbuild links into a Windows test runner
# carry -disable-cmo for Windows, and both manifests still describe. Windows itself is proved by the develop push run.
set -euo pipefail
cd "$(dirname "$0")/../.."

check() {  # <package dir> <test target>
    swift package --package-path "$1" describe >/dev/null
    swift package --package-path "$1" dump-package | python3 -c '
import json, sys
target = next(t for t in json.load(sys.stdin)["targets"] if t["name"] == sys.argv[1])
ok = any(s.get("kind", {}).get("unsafeFlags", {}).get("_0") == ["-disable-cmo"]
         and s.get("condition", {}).get("platformNames") == ["windows"]
         for s in target["settings"])
sys.exit(0 if ok else "FAIL: %s does not carry -disable-cmo for Windows only" % sys.argv[1])
' "$2"
    echo "OK: $1 $2"
}

check daemon StarDaemonTests
check cli GherkinTests
echo "s4654 OK"
