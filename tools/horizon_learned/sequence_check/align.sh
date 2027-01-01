#!/bin/bash
# Star's own ground alignment for the first 640 video frames. Stops its own star run once alignment has been checked and
# the combined horizons are being written, before any frame is cleaned or merged. Run inside one `mason run`.
set -u
C="${CHECK_DIR:-$PWD/.build/horizon-train/check1}"; H="$PWD/tools/horizon_learned/sequence_check"; O=/sp/tmp/check1_10_17_align; export STAR_USE_GPU_FOR_MERGE=0
mkdir -p $O
"$PWD/cli/.build/release/star" --moving-camera --keep-temp-files --no-use-gpu -s -L 639 -l info -f info -o $O "$C/seq/10_17-video" </dev/null > $C/align.log 2>&1 &
P=$!; trap 'kill -TERM $P 2>/dev/null' EXIT
T=""; while kill -0 $P 2>/dev/null; do
  T=$(ls -d $O/star_temp_* 2>/dev/null | head -1)
  if [ -n "$T" ] && [ "$(ls "$T/horizonConsensus" 2>/dev/null | wc -l)" -ge 1 ]; then sleep 20; echo "alignment done, stopping star"; break; fi
  sleep 10
done
kill -INT $P 2>/dev/null; sleep 15; kill -TERM $P 2>/dev/null; wait $P; trap - EXIT
T=$(ls -d $O/star_temp_* | head -1); mkdir -p $C/db/video; cp "$T"/homography.db* $C/db/video/
python3 $H/records.py $C/db/video/homography.db $C/10_17-video.records.json && echo "ALIGN-FINISHED $(du -sh $T | cut -f1)" || echo ALIGN-FAILED
