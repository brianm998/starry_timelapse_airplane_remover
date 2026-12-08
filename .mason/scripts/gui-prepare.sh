#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# What a Debug build of the mac gui needs that git does not hold, for gui-tests.sh and build-gui.sh.
# Run in a checkout (any directory). Links the gitignored artifacts (link-artifacts.sh), makes sure the Debug
# StarDecisionTrees exists (ensure-decision-trees-debug.sh), and prints on stdout, one per line, the extra xcodebuild
# arguments to pass: EXCLUDED_SOURCE_FILE_NAMES=<files> for the sample video, ffmpeg and ffprobe that are missing, so a
# Debug build leaves them out and still bundles them when present (no starTests test reads them). Notes go to stderr.
# Release builds do not use this and still need the files.
set -euo pipefail
cd "$(dirname "$0")/../.."
bash .mason/scripts/link-artifacts.sh >&2 || echo "gui-prepare: link-artifacts failed; building anyway" >&2
.mason/scripts/ensure-decision-trees-debug.sh >&2
skip=""
[ -e gui/videos/11_30_2024-fx3-aurora-topaz-star.mp4 ] || skip="$skip 11_30_2024-fx3-aurora-topaz-star.mp4"
[ -e external_binaries/bin/ffmpeg ] || skip="$skip ffmpeg"
[ -e external_binaries/bin/ffprobe ] || skip="$skip ffprobe"
if [ -n "$skip" ]; then
  echo "gui-prepare: not bundling:$skip (files missing)" >&2
  echo "EXCLUDED_SOURCE_FILE_NAMES=${skip# }"
fi
