#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The inputs the macOS release jobs share. docs/release-local.md.
#
#   macos-deps.sh opencv-if-missing              opencv/lib/macos and opencv/include: kept if there,
#                                                else from MASON's inputs, else built
#   macos-deps.sh decision-trees-if-missing      the release StarDecisionTrees
#   macos-deps.sh videos                         gui/videos, from the ci-assets release
#   macos-deps.sh ffmpeg-ensure <dir> gpl|lgpl   the universal ffmpeg/ffprobe, from MASON's inputs, else built
#   macos-deps.sh ffmpeg-check <dir>             ffmpeg and ffprobe in <dir> are universal
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

opencv_if_missing() {
    if [ -f opencv/lib/macos/libopencv2.a ]; then
        echo "OpenCV: restored from cache"
        return
    fi
    local tar lib
    tar="$(rl_input opencv-macos opencv-macos.tar.gz)"
    lib="$(rl_input opencv-macos lib/macos/libopencv2.a)"
    if [ -n "$tar" ]; then
        tar -xzf "$tar" -C opencv
    elif [ -n "$lib" ]; then
        mkdir -p opencv/lib
        cp -R "$MASON_INPUTS/opencv-macos/lib/macos" opencv/lib/
        cp -R "$MASON_INPUTS/opencv-macos/include" opencv/
    else
        rl_need cmake python3
        (cd opencv && ./release.sh)
    fi
}

decision_trees_if_missing() {
    if [ -f StarDecisionTrees/lib/release/macos/libStarDecisionTrees.a ]; then
        echo "StarDecisionTrees: restored from cache"
    else
        (cd StarDecisionTrees && ./release.sh)
    fi
}

videos() {
    mkdir -p gui/videos
    if rl_on_github; then
        gh release download ci-assets \
            --repo "$GITHUB_REPOSITORY" \
            --pattern '*.mp4' \
            --dir gui/videos
    else
        # a public release: no token. The names are the ones the Xcode project bundles.
        local repo=brianm998/starry_timelapse_airplane_remover name names
        names="$(sed -nE 's/.*path = "?([^";]*\.mp4)"?;.*/\1/p' gui/star.xcodeproj/project.pbxproj | sort -u)"
        [ -n "$names" ] || rl_die "found no video in the Xcode project"
        for name in $names; do
            [ -f "gui/videos/$name" ] && continue
            curl -fsSL --retry 5 -o "gui/videos/$name.part" \
                "https://github.com/$repo/releases/download/ci-assets/$name"
            mv "gui/videos/$name.part" "gui/videos/$name"
        done
    fi
    ls -lh gui/videos
}

ffmpeg_ensure() { # <dir> gpl|lgpl
    local dir=$1 suffix="" from tool
    [ "$2" = gpl ] || suffix=-lgpl
    mkdir -p "$dir"
    from="$(rl_input "ffmpeg-macos-universal$suffix" ffmpeg)"
    if [ -n "$from" ]; then
        from="$(dirname "$from")"
    else
        bash scripts/release/macos-ffmpeg.sh "$2" build smoke
        from="ffmpeg/dist/macos-universal$suffix"
    fi
    for tool in ffmpeg ffprobe LICENSE-ffmpeg.txt BUILDINFO.txt; do
        cp "$from/$tool" "$dir/$tool"
    done
}

ffmpeg_check() { # <dir>
    local t
    chmod +x "$1/ffmpeg" "$1/ffprobe"
    for t in ffmpeg ffprobe; do
        rl_universal "$1/$t" || rl_die "$t lacks an arm64 or x86_64 slice"
        echo "$t: arm64 x86_64"
    done
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
case "${1:-}" in
    opencv-if-missing) opencv_if_missing ;;
    decision-trees-if-missing) decision_trees_if_missing ;;
    videos) videos ;;
    ffmpeg-ensure) ffmpeg_ensure "$2" "$3" ;;
    ffmpeg-check) ffmpeg_check "$2" ;;
    *) rl_die "usage: macos-deps.sh opencv-if-missing|decision-trees-if-missing|videos|ffmpeg-ensure <dir> gpl|lgpl|ffmpeg-check <dir>" ;;
esac
