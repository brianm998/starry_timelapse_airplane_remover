#!/usr/bin/env bash
# s2864 exit check for task #2908: shards.py lists the slowest tests; MASON's StarCore commands set the heap-hunt scale.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/log" <<'LOG'
Test Case '-[A.T fast]' passed (0.100 seconds).
Test Case '-[A.T middle]' passed (2.500 seconds).
Test Case '-[A.T slow]' passed (9.000 seconds).
	 Executed 3 tests, with 0 failures (0 unexpected) in 11.6 (11.6) seconds
LOG
out="$(python3 .mason/scripts/shards.py --parse-only "$tmp/log" --junit "$tmp/j.xml" --slowest 2)"
echo "$out" | grep -q "shards: slowest tests" || { echo "no header"; exit 1; }
echo "$out" | grep -q "9.0 A.T.slow" || { echo "no 9.0"; exit 1; }
echo "$out" | grep -q "2.5 A.T.middle" || { echo "no 2.5"; exit 1; }
! echo "$out" | grep -q "A.T.fast" || { echo "0.1 listed"; exit 1; }
[ "$(echo "$out" | grep -n "A.T.slow" | cut -d: -f1)" -lt "$(echo "$out" | grep -n "A.T.middle" | cut -d: -f1)" ] || { echo "order"; exit 1; }
grep -q 'time=.2.5.' "$tmp/j.xml" || { echo "junit time missing"; exit 1; }
out0="$(python3 .mason/scripts/shards.py --parse-only "$tmp/log" --junit "$tmp/j.xml" --slowest 0)"
! echo "$out0" | grep -q "slowest tests" || { echo "list with 0"; exit 1; }
for key in '^command = .*test-StarCore\|shards.py --package-path StarCore' '^narrow_command = .*package-path StarCore'; do
  grep -- "$key" .mason/mason.toml | grep -q 'STAR_HEAP_HUNT_SCALE=4' || { echo "toml missing scale: $key"; exit 1; }
done
! grep -q STAR_HEAP_HUNT_SCALE .github/workflows/pr-gate.yml || { echo "pr-gate sets scale"; exit 1; }
echo S2864-OK
