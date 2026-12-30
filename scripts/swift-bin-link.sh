#!/bin/bash
# Makes <package dir>/.build/release lead to where `swift build -c release` puts that package's products.
#
# swiftbuild (the default from Swift 6.4) uses .build/out/Products/..., and on Windows much looks for a
# product in .build/release. Run it before or after the build; when the path is already right it does nothing.
#
# Usage: scripts/swift-bin-link.sh <package dir>
set -euo pipefail

if [ $# -ne 1 ]; then
    echo "usage: $0 <package dir>" >&2
    exit 2
fi
package=$1
release=$package/.build/release

windows=false
case "$(uname -s)" in MINGW*|MSYS*) windows=true ;; esac

bin=$(swift build -c release --package-path "$package" --show-bin-path)
bin=${bin%$'\r'}  # in case swift.exe ends its output with \r\n
if $windows; then bin=$(cygpath -u "$bin"); fi

mkdir -p "$bin" "$package/.build"
if [ "$release" -ef "$bin" ]; then exit 0; fi

if $windows; then
    # cmd's rmdir takes away a junction without touching what it points at; it fails on a real directory
    # with files, and on nothing at all, which the rm covers.
    MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' cmd /c rmdir "$(cygpath -w "$release")" 2>/dev/null || rm -rf "$release"
    # A junction, not `ln -s`, which copies in Git Bash. MSYS_NO_PATHCONV keeps /c and /J from being read as paths.
    MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' cmd /c mklink /J "$(cygpath -w "$release")" "$(cygpath -w "$bin")"
else
    rm -rf "$release"
    # absolute, so it resolves from .build whatever directory the caller named the package from
    ln -s "$(cd "$bin" && pwd)" "$release"
fi
if [ ! "$release" -ef "$bin" ]; then
    echo "error: $release does not lead to $bin" >&2
    exit 1
fi
