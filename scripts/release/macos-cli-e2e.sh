#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS end-to-end (installed .pkg)" of cli.yml. A runner installs the package (the workflow's
# step, with sudo); this Mac never installs it, it unpacks it into a temporary folder instead.
#
#   macos-cli-e2e.sh [--dry-run]                          the unsigned package of macos-cli.sh
#   macos-cli-e2e.sh licences <prefix>                    the licences are under <prefix>/share/doc/star
#   macos-cli-e2e.sh self-test <star> <work dir>
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$RL_ROOT/scripts/release/pkg-test.sh"

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
case "${1:-}" in
    licences) licences "$2" ;;
    self-test) self_test "$2" "$3" ;;
    '')
        rl_require_release
        rl_need xcode
        unpacked_test "$(find_pkg star-cli-macos-pkg-unsigned 'star_cli_*_unsigned.pkg')" ;;
    *) rl_die "unknown phase $1" ;;
esac
