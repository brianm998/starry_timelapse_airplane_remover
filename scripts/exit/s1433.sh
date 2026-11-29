#!/bin/bash
# Exit check for s1433 (task #1448): the Linux installer jobs install apt packages with retries.
# No build, no star run, no network: sudo and apt-get are stubs.
set -euo pipefail
cd "$(dirname "$0")/../.."

script=.github/scripts/apt-install.sh
workflow=.github/workflows/kotlin-client.yml
fail() { echo "FAIL: $*" >&2; exit 1; }

bash -n "$script"
[ -x "$script" ] || fail "$script is not executable"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/sudo" <<'STUB'
#!/bin/bash
exec "$@"
STUB
# logs its arguments; the first $APT_FAILS calls fail
cat > "$tmp/bin/apt-get" <<'STUB'
#!/bin/bash
echo "$*" >> "$APT_LOG"
[ "$(wc -l < "$APT_LOG")" -gt "$APT_FAILS" ] || exit 100
STUB
chmod +x "$tmp/bin/sudo" "$tmp/bin/apt-get"

# run <number of failing apt-get calls> <script args>...; leaves $status and $tmp/log
run() {
  local fails=$1
  shift
  : > "$tmp/log"
  status=0
  PATH="$tmp/bin:$PATH" APT_LOG="$tmp/log" APT_FAILS="$fails" APT_RETRY_SLEEP=0 \
    "$script" "$@" > "$tmp/out" 2>&1 || status=$?
}
calls() { grep -c -- " $1" "$tmp/log" || true; }

run 0 --no-install-recommends pkg-a pkg-b
[ "$status" -eq 0 ] || fail "success on the first try exited $status"
[ "$(calls update)" -eq 1 ] && [ "$(calls install)" -eq 1 ] || fail "first try: not one update and one install"
grep -qx -- '-o Acquire::Retries=3 install -y --no-install-recommends pkg-a pkg-b' "$tmp/log" ||
  fail "install did not get the arguments"

# a failed update skips that try's install, so two failing calls are two failed tries
run 2 pkg-a
[ "$status" -eq 0 ] || fail "two failures then success exited $status"
[ "$(calls update)" -eq 3 ] && [ "$(calls install)" -eq 1 ] || fail "two failures: wrong calls"

run 1000 pkg-a
[ "$status" -ne 0 ] || fail "always failing exited 0"
[ "$(calls update)" -eq 3 ] || fail "always failing: not exactly 3 tries"
[ "$(grep -c 'apt install failed (try' "$tmp/out")" -eq 3 ] || fail "always failing: not 3 warnings"

run 0
[ "$status" -ne 0 ] || fail "no arguments exited 0"
[ ! -s "$tmp/log" ] || fail "no arguments still ran apt-get"

! grep -n 'apt-get' "$workflow" || fail "apt-get is still run directly in $workflow"
[ "$(grep -c "^ *$script " "$workflow")" -eq 2 ] || fail "the script is not called twice"
grep -qF -- "$script --no-install-recommends" "$workflow" || fail "linux-package lost --no-install-recommends"
grep -qF -- "$script ./deb/*.deb" "$workflow" || fail "linux-e2e does not install the .deb with recommends"
awk '/^  linux-e2e:/{on=1;next} /^  [a-z0-9-]+:$/{on=0} on' "$workflow" |
  grep -qx ' *\.github/scripts' || fail "linux-e2e sparse checkout lacks .github/scripts"
[ "$(grep -c "^ *paths: .*'$script'" "$workflow")" -eq 2 ] || fail "both paths lists must name the script"

echo "s1433 OK"
