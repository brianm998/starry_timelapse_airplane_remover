# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Shared by the two cli package end-to-end scripts. Sourced after lib.sh.

licences() { # <prefix>
    local f
    for f in COPYING THIRD-PARTY-NOTICES.txt; do
        test -s "$1/share/doc/star/$f" || rl_die "$1/share/doc/star/$f is missing or empty"
    done
}

self_test() { bash cli/packaging/self-test.sh "$1" "$2"; }

# The package from MASON's inputs (the needed job), else the one built in this tree.
find_pkg() { # <artifact> <file name pattern>
    local f
    for f in ${MASON_INPUTS:+"$MASON_INPUTS/$1/"$2} cli/.build/$2; do
        [ -f "$f" ] && { echo "$f"; return 0; }
    done
    rl_die "no $2: not in MASON's inputs ($1) nor in cli/.build"
}

unpacked_test() { # <pkg>
    pkgutil --expand-full "$1" "$RL_TMP/pkg"
    licences "$RL_TMP/pkg/Payload"
    self_test "$RL_TMP/pkg/Payload/bin/star" "$RL_TMP/e2e"
}
