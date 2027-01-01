#!/bin/bash
# shoot.sh NAME SEQUENCE_DIR FRAMES PLACE: star's lines, the network's lines, then both combined. Run inside one `mason run`.
set -euo pipefail
C="${CHECK_DIR:-$PWD/.build/horizon-train/check1}"; H="$PWD/tools/horizon_learned/sequence_check"; B="$H/.build/release/replay"; s=$1 d=$2 n=$3 place=$4
export PLACES="$PWD/.build/horizon-train/places-download/resnet18_places365.pth.tar"
time "$B" detect "$d" "$n" "$C/$s.star.rows"
time tools/horizon_learned/.venv/bin/python -u "$H/net.py" "$d" "$n" "$PWD/.build/horizon-train/round4-seed{}/without-{}.pt" "$place" "$C/$s.net{}" 11 12 13
for k in star net11 net12 net13; do "$B" combine "$C/$s.$k.rows" "$C/$s.records.json" "$n" 6000 4000 "$C/$s.$k.combined.rows"; done
echo "SHOOT-FINISHED $s"
