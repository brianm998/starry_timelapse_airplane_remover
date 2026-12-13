#!/bin/bash

# Builds the star CLI and GUI for macOS and packages them as .pkg installers.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"
# shellcheck source=scripts/prebuilt-current.sh
source "$SCRIPT_DIR/scripts/prebuilt-current.sh"

# ── 1. OpenCV ──────────────────────────────────────────────────────────────────
OPENCV_LIB="opencv/lib/macos/libopencv2.a"
if prebuilt_current "$OPENCV_LIB" "opencv/lib/macos/CACHE_KEY" opencv/cache_key.sh; then
    echo "==> OpenCV: already built, skipping"
else
    echo "==> OpenCV: not current, building now (this takes 15-30 min)..."
    cd opencv
    ./release.sh
    cd "$SCRIPT_DIR"
fi

# ── 2. StarDecisionTrees ───────────────────────────────────────────────────────
DT_LIB="StarDecisionTrees/lib/release/macos/libStarDecisionTrees.a"
if prebuilt_current "$DT_LIB" "StarDecisionTrees/lib/release/macos/CACHE_KEY" StarDecisionTrees/cache_key.sh; then
    echo "==> StarDecisionTrees: already built, skipping"
else
    echo "==> Building StarDecisionTrees release lib..."
    cd StarDecisionTrees
    ./release.sh
    cd "$SCRIPT_DIR"
    echo "==> StarDecisionTrees: done"
fi

# ── 2b. FFmpeg ────────────────────────────────────────────────────────────────
# The gui bundles ffmpeg and ffprobe.  Both slices, or the app fails on one kind of Mac.
FFMPEG_BIN="external_binaries/bin/ffmpeg"
if [ -x "$FFMPEG_BIN" ] && lipo "$FFMPEG_BIN" -verify_arch arm64 >/dev/null 2>&1 \
   && lipo "$FFMPEG_BIN" -verify_arch x86_64 >/dev/null 2>&1; then
    echo "==> FFmpeg: already built, skipping"
else
    echo "==> FFmpeg: not found (or not universal), building now..."
    ./ffmpeg/build.sh --install macos-universal
fi

# ── 3. CLI ────────────────────────────────────────────────────────────────────
echo "==> Building star CLI..."
cd cli
./release.sh
cd "$SCRIPT_DIR"

# ── 4. GUI ────────────────────────────────────────────────────────────────────
echo "==> Building star GUI..."
cd gui
./release.sh
cd "$SCRIPT_DIR"

say 'the release worked'
