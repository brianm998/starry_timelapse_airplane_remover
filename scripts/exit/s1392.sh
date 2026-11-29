#!/usr/bin/env bash
# s1392 exit check for task #1410: relay spike files exist, decision has one verdict and CPU numbers.
set -euo pipefail
r=docs/decisions/1382-horizon-upload-relay-spike.md
test "$(grep -c '^VERDICT: ' "$r")" = 1
grep -q '^VERDICT: \(WORKS\|FAILS\)$' "$r"
grep -qi 'cpu' "$r"
test -f horizon_test_bench/relay/src/index.js
bash -n horizon_test_bench/relay/spike_upload.sh
