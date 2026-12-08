#!/usr/bin/env bash
# s1721 exit check for task #1959: test-horizon_test_bench reaches an xctest summary with >= 48 tests, 0 failures.
set -uo pipefail
export STAR_USE_GPU_FOR_MERGE=0
bash .mason/scripts/link-artifacts.sh || true
bash .mason/scripts/seed-swiftpm.sh horizon_test_bench || exit 1
out="$(mktemp)"; trap 'rm -f "$out"' EXIT
swift test --disable-build-manifest-caching --skip-update --package-path horizon_test_bench >"$out" 2>&1
cat "$out"
line="$(grep -E "Executed [0-9]+ tests?, with [0-9]+ failures?" "$out" | tail -1)"
[ -n "$line" ] || { echo "FAIL: no xctest summary"; exit 1; }
n="$(echo "$line" | sed -E 's/.*Executed ([0-9]+) tests?.*/\1/')"
f="$(echo "$line" | sed -E 's/.*with ([0-9]+) failures?.*/\1/')"
[ "$n" -ge 48 ] && [ "$f" -eq 0 ] || { echo "FAIL: $line"; exit 1; }
echo "OK: $line"
