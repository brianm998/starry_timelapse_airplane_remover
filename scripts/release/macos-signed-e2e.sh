#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS end-to-end (signed + notarized .pkg)" of cli.yml. A runner installs the package (the
# workflow's step, with sudo); this Mac never installs it, it unpacks it into a temporary folder.
#
#   macos-signed-e2e.sh [--dry-run]           everything; a dry run skips the signature and ticket checks
#   macos-signed-e2e.sh check-signature|check-notarization <pkg>
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$RL_ROOT/scripts/release/pkg-test.sh"

check_signature() { pkgutil --check-signature "$@"; }
check_notarization() { xcrun stapler validate "$@"; }

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
case "${1:-}" in
    check-signature) shift; check_signature "$@" ;;
    check-notarization) shift; check_notarization "$@" ;;
    '')
        rl_require_release
        rl_need xcode
        pkg="$(find_pkg star-cli-macos-pkg 'star_cli_*.pkg')"
        if [ "$RL_DRY" != true ]; then
            check_signature "$pkg"
            check_notarization "$pkg"
        fi
        unpacked_test "$pkg" ;;
    *) rl_die "unknown phase $1" ;;
esac
