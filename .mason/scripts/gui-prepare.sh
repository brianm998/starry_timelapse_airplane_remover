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
# GitHub's hosted runners older than macOS 26 (Xcode 26.3) kill actool's asset agent on gui/star/StarIcon.icon
# (IBPlatformToolFailureException, CompileAssetCatalogVariant), so build-gui and test-gui fail there with no
# change of ours to blame (decisions 0651, 0652, 1876; task #2079). Drop the icon from that checkout only: never on a
# Mac or node, nor on macOS 26+, and never in release or signed builds. stdout is the argument list, so the strip talks on stderr.
if [ "${GITHUB_ACTIONS:-}" = true ] && [ "$(/usr/bin/sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
  bash scripts/ci/strip-app-icon.sh >&2
fi
skip=""
[ -e gui/videos/11_30_2024-fx3-aurora-topaz-star.mp4 ] || skip="$skip 11_30_2024-fx3-aurora-topaz-star.mp4"
[ -e external_binaries/bin/ffmpeg ] || skip="$skip ffmpeg"
[ -e external_binaries/bin/ffprobe ] || skip="$skip ffprobe"
if [ -n "$skip" ]; then
  echo "gui-prepare: not bundling:$skip (files missing)" >&2
  echo "EXCLUDED_SOURCE_FILE_NAMES=${skip# }"
fi
