#!/usr/bin/env bash
# s1511 exit check for task #1543: the build-decision_tree_generator suite command passes in a worktree
# that has not had the setup step (no StarDecisionTrees links).
if [ -n "${MASON_SKIP_SWIFT:-}" ]; then echo "s1511 skipped: MASON_SKIP_SWIFT is set"; exit 0; fi
if [ "$(uname)" != Darwin ]; then echo "s1511 skipped: not macOS"; exit 0; fi
if ! command -v swift >/dev/null 2>&1; then echo "s1511 skipped: swift is missing"; exit 0; fi
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."

# Links only: never delete through them, and leave real directories (the main checkout's) alone.
for link in StarDecisionTrees/include StarDecisionTrees/lib; do
  if [ -L "$link" ]; then rm "$link"; fi
done

# The suite's own command from mason.toml, so this checks what MASON runs.
command=$(sed -n '/^\[suite\.build-decision_tree_generator\]$/,/^\[suite\.build-monitor\]$/s/^command = "\(.*\)"$/\1/p' .mason/mason.toml)
[ -n "$command" ] || { echo "FAIL: no build-decision_tree_generator command in .mason/mason.toml"; exit 1; }
log=$(mktemp)
trap 'rm -f "$log"' EXIT
bash -c "$command" 2>&1 | tee "$log"
grep -qx 'BUILD-build-decision_tree_generator-OK' "$log" || { echo "FAIL: no OK line"; exit 1; }
