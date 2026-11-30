#!/usr/bin/env bash
# s1435 exit check for task #1429: horizon_test_bench resolves with https refused, its tests pass, and
# its MASON suites are wired. Run .mason/scripts/link-artifacts.sh first (link errors mean it has not).
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A fresh scratch directory stands in for a new worktree, without deleting .build.
bash .mason/scripts/seed-swiftpm.sh horizon_test_bench "$tmp"
GIT_ALLOW_PROTOCOL=file swift package --package-path horizon_test_bench --scratch-path "$tmp" resolve --skip-update
git diff --exit-code -- horizon_test_bench/Package.resolved

bash .mason/scripts/seed-swiftpm.sh horizon_test_bench
swift test --disable-build-manifest-caching --skip-update --package-path horizon_test_bench
git diff --exit-code -- horizon_test_bench/Package.resolved

uv run --project pipeline pytest pipeline/tests/test_mason_toml_horizon_bench.py pipeline/tests/test_mason_toml_nodes.py
echo "s1435 OK"
