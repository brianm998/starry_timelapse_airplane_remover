#!/bin/bash
# Sourced by the release scripts. prebuilt_current <lib> <stamp> <key-script>
# returns 0 when <lib> exists and <stamp> holds exactly the output of
# <key-script>; otherwise prints why on stdout and returns 1.
prebuilt_current() {
    local lib="$1" stamp="$2" keyscript="$3" current recorded
    if [ ! -f "$lib" ]; then
        echo "    missing: $lib"
        return 1
    fi
    if [ ! -f "$stamp" ]; then
        echo "    no stamp: $stamp"
        return 1
    fi
    current="$(bash "$keyscript")" || { echo "    cannot compute current key from $keyscript"; return 1; }
    recorded="$(tr -d '\r\n' < "$stamp")"
    if [ "$recorded" != "$current" ]; then
        echo "    stamp $recorded != current $current"
        return 1
    fi
    return 0
}
