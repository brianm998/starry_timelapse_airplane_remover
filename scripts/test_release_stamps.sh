#!/bin/bash
# Tests prebuilt_current: missing lib, no stamp, stale stamp, matching stamp.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=prebuilt-current.sh
source "$HERE/prebuilt-current.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf '#!/bin/bash\necho abc123\n' > "$T/key.sh"
LIB="$T/lib.a"; STAMP="$T/CACHE_KEY"
fail=0
expect() { # <want 0|1> <name>
    local rc=0; prebuilt_current "$LIB" "$STAMP" "$T/key.sh" >/dev/null || rc=$?
    if [ "$rc" != "$1" ]; then echo "FAIL: $2 (rc=$rc)"; fail=1; else echo "ok: $2"; fi
}
expect 1 "missing lib"
touch "$LIB"; expect 1 "no stamp"
echo old > "$STAMP"; expect 1 "stale stamp"
echo abc123 > "$STAMP"; expect 0 "matching stamp"
printf 'abc123\r\n' > "$STAMP"; expect 0 "matching stamp, CRLF"
rm "$LIB"; expect 1 "stamp but no lib"
# the real key scripts run
bash "$HERE/../StarDecisionTrees/cache_key.sh" >/dev/null && echo "ok: StarDecisionTrees/cache_key.sh runs" || { echo "FAIL: dt key"; fail=1; }
exit $fail
