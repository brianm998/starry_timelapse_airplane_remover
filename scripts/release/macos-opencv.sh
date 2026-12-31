#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "OpenCV (macOS, macos-15)" of opencv.yml: the universal libopencv2.a.
#
#   macos-opencv.sh [--dry-run]     all of it, on this Mac: also packs .release-out/opencv-macos.tar.gz
#   macos-opencv.sh build           the workflow's step
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

build() { (cd opencv && ./release.sh); }

package() {
    rl_universal opencv/lib/macos/libopencv2.a || rl_die "libopencv2.a is not universal"
    mkdir -p .release-out
    tar -czf .release-out/opencv-macos.tar.gz -C opencv lib/macos include
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
if [ $# = 0 ]; then
    rl_require_release
    rl_fresh
    rl_need xcode git cmake python3 eigen
    set -- build package
fi
for phase in "$@"; do
    case "$phase" in
        build) build ;;
        package) package ;;
        *) rl_die "unknown phase $phase" ;;
    esac
done
