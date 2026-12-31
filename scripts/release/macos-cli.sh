#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS (macos-15)" of cli.yml: the cli built with SwiftPM, smoke-tested, in an unsigned package.
#
#   macos-cli.sh [--dry-run] [opencv|decision-trees|build|smoke|resources|package ...]   no phase: all
#
# Makes cli/.build/release/star and cli/.build/star_cli_<version>_unsigned.pkg.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

build() {
    cd cli
    swift build -c release
    strip .build/release/star
    cd ..
}

smoke() {
    rl_on_github || rm -rf star-smoke-output
    cli/.build/release/star -l info test_data/test_a7sii_10 star-smoke-output
    # Count the visible directory entries as in the existing smoke test.
    # shellcheck disable=SC2012
    ACTUAL=$(ls -1 star-smoke-output/ | wc -l | tr -d ' ')
    if [ "$ACTUAL" -ne 19 ]; then
        rl_on_github && ls -la star-smoke-output/
        rl_die "Expected 19 output files, got $ACTUAL"
    fi
    echo "Smoke test passed: $ACTUAL/19 output files"
}

# The release package is assembled from StarCore/Sources/StarCore/Resources, and SwiftPM's bundle is a
# copy of exactly that directory. If Package.swift ever lists another resource this stops matching.
resources() {
    local bundle=cli/.build/release/StarCore_StarCore.bundle
    # newer SwiftPM (Xcode 27.3 here) nests the files, as an Xcode-built bundle does; make_pkg.sh reads both
    [ ! -d "$bundle/Contents/Resources" ] || bundle="$bundle/Contents/Resources"
    diff -r StarCore/Sources/StarCore/Resources "$bundle"
}

package() {
    local version
    version=$(cd StarCore && perl version.pl)
    cli/make_pkg.sh cli/.build/release/star StarCore/Sources/StarCore/Resources \
        "$version" "cli/.build/star_cli_${version}_unsigned.pkg"
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
if [ $# = 0 ]; then
    rl_require_release
    rl_fresh
    rl_need xcode git eigen
    set -- opencv decision-trees build smoke resources package
fi
for phase in "$@"; do
    case "$phase" in
        opencv) bash scripts/release/macos-deps.sh opencv-if-missing ;;
        decision-trees) bash scripts/release/macos-deps.sh decision-trees-if-missing ;;
        build) build ;;
        smoke) smoke ;;
        resources) resources ;;
        package) package ;;
        *) rl_die "unknown phase $phase" ;;
    esac
done
