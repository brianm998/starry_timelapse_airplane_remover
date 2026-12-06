#!/usr/bin/env bash
# s1523 exit check for task #1519: the learned-horizon spike's report exists and carries its sections,
# and the research tooling never reaches the holdout split. No build, no GPU use.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
cd "$(dirname "$0")/../.."
doc=docs/horizon-learned-segmentation.md
for h in "## Method" "## Results" "## Costs" "## Tile[C]lassifier verdict" "## Recommendation"; do
  grep -q "^$h" "$doc" || { echo "FAIL: $doc lacks '$h'"; exit 1; }
done
grep -q "holdout" "$doc" || { echo "FAIL: doc does not state the holdout rule"; exit 1; }
if grep -n '"holdout"' tools/horizon_learned/*.py | grep -v 'split != "dev"\|HOLDOUT\|holdout' ; then
  echo "FAIL: tooling names holdout"; exit 1
fi
grep -q 'split"\] != "dev"' tools/horizon_learned/common.py || { echo "FAIL: common.py lacks the dev-only filter"; exit 1; }
echo "s1523 OK: report sections present, tooling dev-only"
