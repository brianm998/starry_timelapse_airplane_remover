#!/usr/bin/env bash
# Proves a swift test log ran a plausible number of tests ("not a vacuous green").
#
#   scripts/ci/prove-tests-ran.sh <log> <min executed> <max skipped> [label]
#
# Reads the last "Executed N tests, with K tests skipped" line of the log (the suite total).  Fails when N is under the floor or K over the
# ceiling.  Floors are about 98% of what a green run executed (check_test_floors.py marks stale ones)
# and ceilings about twice what it skipped.
set -u
if [ $# -lt 3 ]; then
    echo "usage: $0 <log> <min executed> <max skipped> [label]" >&2
    exit 2
fi
log=$1 floor=$2 ceiling=$3 label=${4:-$1}
line=$(grep -E 'Executed [0-9]+ tests?' "$log" 2>/dev/null | tail -1)
n=$(grep -Eo 'Executed [0-9]+' <<<"$line" | grep -Eo '[0-9]+' || true)
k=$(grep -Eo 'with [0-9]+ tests? skipped' <<<"$line" | grep -Eo '[0-9]+' || true)
n=${n:-0}
k=${k:-0}
echo "$label: $n tests executed, $k skipped (floor $floor, skip ceiling $ceiling)"
if [ "$n" -lt "$floor" ]; then
    echo "::error::$label executed $n tests, under the floor of $floor; update the floor in pr-gate.yml when tests are deliberately removed"
    exit 1
fi
if [ "$k" -gt "$ceiling" ]; then
    echo "::error::$label skipped $k tests, over the skip ceiling of $ceiling; update the ceiling in pr-gate.yml when tests are deliberately skipped"
    exit 1
fi
