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

# Homebrew under /usr/local is Intel. Its meson runs under Rosetta, takes this Mac for x86_64 and
# links dav1d's x86 assembly into the arm64 build. meson is pure Python, so run the same one with an
# arm64 python3, from a wrapper in the temporary folder.
native_meson() {
    rl_on_github && return 0
    [ "$(uname -m)" = arm64 ] || return 0
    local meson python site
    meson="$(command -v meson)"
    python="$(sed -n '1s/^#!\([^ ]*\).*/\1/p' "$meson")"
    { [ -n "$python" ] && ! lipo "$python" -verify_arch arm64 >/dev/null 2>&1; } || return 0
    site="$("$python" -c 'import mesonbuild, os; print(os.path.dirname(os.path.dirname(mesonbuild.__file__)))')"
    [ -x /opt/homebrew/bin/python3 ] ||
        rl_die "$meson runs on an x86_64 Python: brew install meson under /opt/homebrew"
    mkdir -p "$RL_TMP/bin"
    printf '#!/bin/sh\nPYTHONPATH=%s exec /opt/homebrew/bin/python3 -m mesonbuild.mesonmain "$@"\n' \
        "$(printf '%q' "$site")" > "$RL_TMP/bin/meson"
    chmod +x "$RL_TMP/bin/meson"
    export PATH="$RL_TMP/bin:$PATH"
}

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
    rl_fresh
    set -- build smoke smoke-x86_64-if-rosetta
fi
for phase in "$@"; do
    case "$phase" in
        build) rl_need xcode git curl perl make cmake meson ninja nasm pkg-config; native_meson; build ;;
        smoke) smoke ;;
        smoke-x86_64) smoke_x86_64 ;;
        smoke-x86_64-if-rosetta)
            # not fatal, as in the workflow: a Mac without Rosetta says nothing about the binary
            smoke_x86_64 || echo "warning: the x86_64 smoke test did not pass" ;;
        *) rl_die "unknown phase $phase" ;;
    esac
done
