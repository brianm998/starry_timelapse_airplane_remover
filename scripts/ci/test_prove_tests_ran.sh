#!/usr/bin/env bash
# Tests scripts/ci/prove-tests-ran.sh on fixture logs: healthy, under the floor, over the skip ceiling, no summary line.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
check() { # name expected-exit log floor ceiling
    out=$("$here/prove-tests-ran.sh" "$4" "$5" "$6" t 2>&1); rc=$?
    if [ "$rc" -ne "$2" ]; then echo "FAIL $1: exit $rc, want $2: $out"; fail=1; else echo "ok   $1"; fi
}
mklog() { printf "Executed 5 tests, with 0 failures\nExecuted %s tests, with %s tests skipped and 0 failures in 1.0 seconds\n" "$2" "$3" > "$1"; }
mklog "$tmp/healthy" 1813 14
mklog "$tmp/low" 1 0
mklog "$tmp/skippy" 1813 31
mklog "$tmp/edge" 1700 30
printf 'nothing here\n' > "$tmp/none"
check healthy 0 x "$tmp/healthy" 1700 30
check "one-test log is red" 1 x "$tmp/low" 1700 30
check "over the skip ceiling is red" 1 x "$tmp/skippy" 1700 30
check "exactly the floor and ceiling pass" 0 x "$tmp/edge" 1700 30
check "no summary line is red" 1 x "$tmp/none" 1700 30
check "missing log is red" 1 x "$tmp/absent" 1700 30
out=$("$here/prove-tests-ran.sh" "$tmp/low" 1700 30 L 2>&1)
case "$out" in *"floor of 1700"*"update the floor in pr-gate.yml"*) echo "ok   message names floor";; *) echo "FAIL message: $out"; fail=1;; esac
exit "$fail"
