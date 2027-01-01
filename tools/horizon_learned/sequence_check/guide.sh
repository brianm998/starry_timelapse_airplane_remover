#!/bin/bash
# Check 3, one queued job per shoot: star's guided detector with each network's line as the prior, then the combining step.
set -uo pipefail
C="${CHECK_DIR:-$PWD/.build/horizon-train/check1}"; H="$PWD/tools/horizon_learned/sequence_check"; export STAR_USE_GPU_FOR_MERGE=0
if [ "${1:-}" = inner ]; then
  set -e; s=$2 d=$3 n=$4
  for k in 11 12 13; do
    time "$H/.build/release/replay" guide "$d" "$n" "$C/$s.net$k.rows" all "$C/$s.guide$k.rows"
    "$H/.build/release/replay" combine "$C/$s.guide$k.rows" "$C/$s.records.json" "$n" 6000 4000 "$C/$s.guide$k.combined.rows"
  done; echo "SHOOT-FINISHED $s"; exit 0
fi
while read -r s d n; do
  ~/.config/mason/bin/mason run --needs compile --exclusive --label "check3-$s" -- /bin/bash "$H/guide.sh" inner "$s" "$d" "$n" </dev/null || { echo "CHECK3-FAILED $s"; exit 1; }
done <<L
10_17-video $C/seq/10_17-video 640
05_16_2026-a9-3 /op/tmp/LRT_05_16_2026-a9-3 1407
03_01_2025-a9-1 /op/tmp/LRT_03_01_2025-a9-1 1865
L
echo CHECK3-FINISHED
