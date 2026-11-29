#!/usr/bin/env bash
# s1422 exit check for task #1411: relay unit tests pass, e2e script parses, docs are there. No network.
set -euo pipefail
PATH=$PATH:/usr/local/bin  # node on this Mac
r=horizon_test_bench/relay
(cd "$r" && node --test test/*.test.js)
node --check "$r/e2e.mjs"
for f in PROTOCOL.md README.md src/index.js; do test -s "$r/$f"; done
