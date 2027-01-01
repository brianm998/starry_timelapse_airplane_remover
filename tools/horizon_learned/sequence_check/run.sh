#!/bin/bash
# Check 1, one queued job per shoot, shortest first. Needs the replay tool built (build.sh).
C="${CHECK_DIR:-$PWD/.build/horizon-train/check1}"; H="$PWD/tools/horizon_learned/sequence_check"; export STAR_USE_GPU_FOR_MERGE=0
while read -r s d n place; do
  ~/.config/mason/bin/mason run --needs compile --exclusive --label "check1-$s" -- /bin/bash "$H/shoot.sh" "$s" "$d" "$n" "$place" </dev/null || { echo "CHECK1-FAILED $s"; exit 1; }
done <<L
10_17-fixed $C/seq/10_17-fixed 199 10_17_2026
10_17-video $C/seq/10_17-video 640 10_17_2026
05_16_2026-a9-3 /op/tmp/LRT_05_16_2026-a9-3 1407 lake
03_01_2025-a9-1 /op/tmp/LRT_03_01_2025-a9-1 1865 03_01_2025-a9-1
L
echo CHECK1-FINISHED
