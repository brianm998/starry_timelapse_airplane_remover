#!/usr/bin/env bash
# s1397 exit check for task #1420: decision_tree_generator builds from the repo root with
# --package-path (relative ../StarDecisionTrees paths would resolve beside the checkout), and
# Package.swift holds no relative StarDecisionTrees path. Needs .mason/scripts/link-artifacts.sh
# run first. No star run, no GPU use.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(git rev-parse --show-toplevel)"
if grep -n '"[^"]*\.\./StarDecisionTrees' decision_tree_generator/Package.swift | grep -v Context.packageDirectory; then
  echo "FAIL: relative StarDecisionTrees path left in decision_tree_generator/Package.swift"
  exit 1
fi
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
if ! swift build --disable-build-manifest-caching --package-path decision_tree_generator >"$log" 2>&1; then
  tail -40 "$log"
  echo "FAIL: decision_tree_generator did not build"
  exit 1
fi
if grep -q "no such module 'StarDecisionTrees'" "$log"; then
  echo "FAIL: StarDecisionTrees not found"
  exit 1
fi
echo "s1397 OK: decision_tree_generator builds from the repo root"
