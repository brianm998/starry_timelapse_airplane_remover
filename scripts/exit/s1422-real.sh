#!/usr/bin/env bash
# s1422 live check (A1, A2) against a deployed dev relay; see horizon_test_bench/relay/README.md.
# Needs RELAY_URL, GITHUB_TOKEN and GITHUB_OWNER. Fails, never skips, without them.
set -euo pipefail
PATH=$PATH:/usr/local/bin
: "${RELAY_URL:?}" "${GITHUB_TOKEN:?}" "${GITHUB_OWNER:?}"
node horizon_test_bench/relay/e2e.mjs
