#!/usr/bin/env bash
# Tests for gradle-warm-retry.sh with stub commands (no Gradle, no network): bash scripts/ci/test_gradle_warm_retry.sh
set -u
script="$(cd "$(dirname "$0")" && pwd)/gradle-warm-retry.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failed=0

# A stub that logs each call to $tmp/<name> and fails its first <n> calls.
cat > "$tmp/stub" <<'STUB'
#!/usr/bin/env bash
echo call >> "$1"
[ "$(wc -l < "$1")" -gt "$2" ]
STUB
chmod +x "$tmp/stub"

# case <name> <download failures> <compile failures> <want status 0|1> <want downloads> <want compiles>
check() {
  rm -f "$tmp/download" "$tmp/compile"
  GRADLE_WARM_SLEEP_SCALE=0 GRADLE_WARM_CMD="$tmp/stub $tmp/download $2" GRADLE_COMPILE_CMD="$tmp/stub $tmp/compile $3" \
    bash "$script" > "$tmp/out" 2>&1
  status=$?
  [ "$status" -eq 0 ] || status=1
  downloads=0; [ -f "$tmp/download" ] && downloads=$(($(wc -l < "$tmp/download")))
  compiles=0; [ -f "$tmp/compile" ] && compiles=$(($(wc -l < "$tmp/compile")))
  if [ "$status $downloads $compiles" = "$4 $5 $6" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: status/downloads/compiles = $status $downloads $compiles, want $4 $5 $6"; cat "$tmp/out"; failed=1
  fi
}

check "all pass" 0 0 0 1 1
check "a failing download is retried, then compiles once" 2 0 0 3 1
check "a download that never works fails after five attempts, without compiling" 9 0 1 5 0
check "a failing compile is not retried" 0 9 1 1 1
exit "$failed"
