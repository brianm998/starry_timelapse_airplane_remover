#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The jobs "macOS universal" (ffmpeg-gpu.yml, gpl) and "macOS universal LGPL" (ffmpeg-lgpl.yml, lgpl):
# the universal ffmpeg and ffprobe, in ffmpeg/dist/macos-universal[-lgpl].
#
#   macos-ffmpeg.sh [--dry-run] gpl|lgpl [build|smoke|smoke-x86_64 ...]     no phase: all three
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
suffix=""
lgpl=""
case "${1:-}" in
    gpl) ;;
    lgpl) suffix=-lgpl; lgpl=--lgpl ;;
    *) rl_die "usage: macos-ffmpeg.sh [--dry-run] gpl|lgpl [build|smoke|smoke-x86_64 ...]" ;;
esac
shift
dist="ffmpeg/dist/macos-universal$suffix"

build() { ./ffmpeg/build.sh $lgpl macos-universal; }

smoke() { ./ffmpeg/smoke_test.sh $lgpl --target macos-universal "$dist"; }

smoke_x86_64() {
    local tool
    mkdir x64
    for tool in ffmpeg ffprobe; do
        lipo -thin x86_64 "$dist/$tool" -output "x64/$tool"
        codesign --force --sign - "x64/$tool"
    done
    arch -x86_64 x64/ffmpeg -hide_banner -version | head -n 1
    arch -x86_64 ./ffmpeg/smoke_test.sh $lgpl --target macos-x64 x64
}

if [ $# = 0 ]; then
    rl_require_release
    set -- build smoke smoke-x86_64-if-rosetta
fi
for phase in "$@"; do
    case "$phase" in
        build) rl_need xcode git curl perl make cmake meson ninja nasm pkg-config; build ;;
        smoke) smoke ;;
        smoke-x86_64) smoke_x86_64 ;;
        smoke-x86_64-if-rosetta)
            # not fatal, as in the workflow: a Mac without Rosetta says nothing about the binary
            smoke_x86_64 || echo "warning: the x86_64 smoke test did not pass" ;;
        *) rl_die "unknown phase $phase" ;;
    esac
done
