#!/usr/bin/env bash
# The per-feature result table of a desktop job (several features, one Gradle run each, see run-desktop-features.sh).
#
#   gherkin/summarize-desktop-features.sh <feature>...
#
# run-desktop-features.sh marks a feature that passed its "not a vacuous green" check with star-desktop/build/gherkin-each/<feature>/PASSED
# and proves it itself; this reads those markers after the last attempt.  A PASSED_ON_RETRY marker (the kind of hang) makes the row "passed on retry", and the end names them.  It writes one row
# per feature to $GITHUB_STEP_SUMMARY and an `::error::` for each feature without a marker.  It exits 1 when any feature has none, so it
# is also what fails the job if the run step was cut off by its timeout before the script could say so.

# STAR_GHERKIN_QUARANTINE (one `feature|ticket|reason` per line, see run-desktop-features.sh): a quarantined feature without a marker is a
# "⚠ failed (quarantined, #id)" row and a ::warning::, and does not fail the job.

set -u

# Prints "ticket|reason" for a quarantined feature, returns 1 for any other.
quarantined() {
    local name ticket reason
    while IFS='|' read -r name ticket reason; do
        if [ "$name" = "$1" ]; then
            printf '%s|%s\n' "$ticket" "$reason"
            return 0
        fi
    done <<<"${STAR_GHERKIN_QUARANTINE:-}"
    return 1
}

if [ $# -lt 1 ]; then
    echo "usage: $0 <feature>..." >&2
    exit 2
fi

each="$(dirname "$0")/../star-desktop/build/gherkin-each"
bad=0
rows=""
retried=""
if [ ! -d "$each" ]; then
    echo "::error::gherkin/run-desktop-features.sh never started (no $each): a step before the run step failed or timed out"
fi
for f in "$@"; do
    if [ -f "$each/$f/PASSED" ]; then
        mark="✅ passed"
        if [ -f "$each/$f/PASSED_ON_RETRY" ]; then
            mark="✅ passed on retry ($(head -n1 "$each/$f/PASSED_ON_RETRY"))"
            retried="$retried $f"
        fi
    elif q=$(quarantined "$f"); then
        t=${q%%|*}
        case "$t" in needed) t="no ticket yet" ;; *) t="#$t" ;; esac
        mark="⚠ failed (quarantined, $t)"
        echo "::warning::$f: no PASSED marker (quarantined: ${q#*|}, ticket ${q%%|*})"
    else
        mark="❌ failed or did not run"
        echo "::error::$f: no PASSED marker, the feature failed or never ran"
        first=$(grep -m1 -hE '<failure |<error ' "$each/$f"/results/*.xml 2>/dev/null | cut -c1-400)
        [ -z "$first" ] || echo "::error::$f: first failure: $first"
        bad=1
    fi
    rows="$rows| $f | $mark |"$'\n'
done

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
        echo "### Feature results"
        echo
        echo "| feature | result |"
        echo "| --- | --- |"
        printf '%s' "$rows"
        echo
    } >> "$GITHUB_STEP_SUMMARY"
fi

if [ -n "$retried" ]; then
    # shellcheck disable=SC2086
    set -- $retried
    line="$# features passed on retry:$retried"
    echo "$line"
    echo "::notice::$line"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then printf '%s\n' "$line" >> "$GITHUB_STEP_SUMMARY"; fi
fi

exit "$bad"
