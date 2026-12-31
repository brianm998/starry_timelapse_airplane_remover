#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS end-to-end (installed app)" of kotlin-client.yml: the packaged app's own --self-test,
# which opens no window.
#
#   macos-desktop-e2e.sh [--dry-run]                 unpack, licences and self-test
#   macos-desktop-e2e.sh unpack|licences|self-test   the workflow's steps
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

unpack() {
    local tar
    tar="$(rl_input app-image-macos star-desktop-app.tar)"
    mkdir -p e2e-app && tar -C e2e-app -xf "${tar:-star-desktop-app.tar}"
}

licences() {
    local f
    for f in COPYING THIRD-PARTY-NOTICES.txt; do
        test -s "e2e-app/Star.app/Contents/app/resources/$f" || rl_die "$f is missing or empty in the app's resources"
    done
}

self_test() {
    # on the owner's Mac, no window and no Dock icon, whatever the app's code loads
    rl_on_github || export JAVA_TOOL_OPTIONS=-Djava.awt.headless=true
    bash star-desktop/packaging/self-test.sh e2e-app e2e-work
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
if [ $# = 0 ]; then
    rl_require_release
    rl_need xcode
    set -- unpack licences self-test
fi
for phase in "$@"; do
    case "$phase" in
        unpack) unpack ;;
        licences) licences ;;
        self-test) self_test ;;
        *) rl_die "unknown phase $phase" ;;
    esac
done
