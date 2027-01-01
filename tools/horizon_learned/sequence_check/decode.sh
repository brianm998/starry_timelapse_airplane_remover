#!/bin/bash
# The 10_17 ProRes video as 16-bit TIFF, converted as star's own extraction does (VideoColor.decodeFilter, FrameDecodeFormat.tiff16).
set -uo pipefail
V=/sp/tmp/10_17_2026-a9-1_ProRes-444_Rec.709F_OriRes_30_UHQ.mov; O=/sp/tmp/LRT_10_17_2026-a9-1
mkdir "$O" || { echo DECODE-FAILED folder exists; exit 1; }
~/.config/mason/bin/mason run --needs compile --exclusive --label check1-decode -- external_binaries/bin/ffmpeg -nostdin -hide_banner -loglevel warning -stats_period 30 -stats -n -i "$V" -map 0:v:0 -fps_mode passthrough \
  -vf "scale=in_color_matrix=bt709:in_range=tv:flags=accurate_rnd+full_chroma_int+full_chroma_inp,format=rgb48le" -pix_fmt rgb48le -compression_algo raw "$O/image_%04d.tiff" || { echo DECODE-FAILED; exit 1; }
n=$(ls "$O" | wc -l | tr -d ' '); [ "$n" = 1929 ] || { echo "DECODE-FAILED $n frames"; exit 1; }
echo DECODE-FINISHED "$n"; df -h "$O" | tail -1
