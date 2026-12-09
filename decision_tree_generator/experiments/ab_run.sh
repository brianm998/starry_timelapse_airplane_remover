#!/bin/bash
# One arm of the end-to-end classifier A/B: run today's cli over a copied window of frames with the blob
# stage on (-c selective), keep the per-frame blob files and decisions (-w, --keep-temp-files), write no
# output frames (-s).  Arm "legacy" sets STAR_CLASSIFIER=legacy (the generated forests); any other arm uses
# the models that ship in StarCore's Resources/Classifiers.  Each arm gets its own copy of the frames (an APFS
# clone), because the cli derives its temp directory from the input directory's name.
#
# Disk: --keep-temp-files keeps every intermediate image (aligned, subtracted, previews…), about 8 GB for 50
# frames at 12 MP, 16 GB at 24 MP and 47 GB at 42 MP.  The first version of this script left them all in place
# and filled the disk of the machine it ran on.  So: it refuses to start with less than MIN_FREE_GB free
# (default 60), and when the run ends it deletes everything but outliers/ and horizonReference/, and the clone.
#
#   ab_run.sh <ab-root> <star-binary> <short> <arm> [extra star options…]
set -u
root=$1; star=$2; short=$3; arm=$4; shift 4
runs="$root/$short/runs"
input="$runs/${short}_${arm}"
temp="$runs/star_temp_${short}_${arm}"
log="$runs/${short}_${arm}.log"
mkdir -p "$runs"
free=$(df -g "$root" | awk 'NR==2 {print $4}')
if [ "$free" -lt "${MIN_FREE_GB:-60}" ]; then
  echo "AB-RUN-REFUSED $short $arm: ${free} GB free, need ${MIN_FREE_GB:-60}" > "$log"; exit 3
fi
if [ ! -d "$input" ]; then cp -c -R "$root/$short/frames" "$input"; fi
export STAR_CLASSIFIER=""
[ "$arm" = legacy ] && export STAR_CLASSIFIER=legacy
echo "AB-RUN-START $short $arm $(date) STAR_CLASSIFIER=$STAR_CLASSIFIER free=${free}GB $*" > "$log"
/usr/bin/time -l nice -n 10 "$star" -c selective -w --keep-temp-files -s -l info "$@" "$input" >> "$log" 2>&1
status=$?
if [ -d "$temp" ]; then
  find "$temp" -mindepth 1 -maxdepth 1 -type d ! -name outliers ! -name horizonReference -exec rm -rf {} +
fi
rm -rf "$input" "${input}-star-v-"*
echo "AB-RUN-EXIT $status $(date)" >> "$log"
