#!/usr/bin/env bash
# "Prove the scenarios ran": the vacuous-green check of the XCTest legs (swift test for the cli, xcodebuild for the macOS gui), for a
# job that runs several features one after another, plus the per-feature result table of the job summary.
#
#   gherkin/prove-xctest-features.sh <cli|gui> <log file> <feature>...
#
# Exit codes alone are not proof (`xcodebuild -only-testing` matching nothing exits 0 having run nothing), so the job fails unless
#   * the log has `Executed N tests, with 0 failures`, N being the number of features given, and no run with a failure, and
#   * every feature has its `test<Name>Feature` line `passed` and none of them `skipped`.
# Every feature is checked, not just up to the first miss, and each one that is not proved gets its own `::error::` naming it, so a
# shard's job list entry and annotations still say which feature failed.  For the gui, no other "Executed N tests" line may exist.
# STAR_GHERKIN_QUARANTINE (gherkin/quarantine.json, one `feature|ticket|reason` per line): a quarantined feature may fail.  Then the log
# must say `Executed N tests, with K failures`, K being exactly the number of quarantined features shown as failed (no other count is
# accepted), and the failure is a ::warning:: instead of an ::error::.  Every other feature must still be proved.
# One markdown row per feature goes to $GITHUB_STEP_SUMMARY (when set).

set -u

if [ $# -lt 3 ]; then
    echo "usage: $0 <cli|gui> <log file> <feature>..." >&2
    exit 2
fi
mode=$1
log=$2
shift 2
count=$#

case "$mode" in
    cli) line() { echo "$1.*$2"; } ;;
    gui) line() { echo "Test [Cc]ase '.*$1.*' $2"; } ;;
    *) echo "mode must be cli or gui, not $mode" >&2; exit 2 ;;
esac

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

# the result of one feature in the log: passed, failed, skipped or "did not run"
result_of() {
    local t
    t="test$(echo "${1:0:1}" | tr a-z A-Z)${1:1}Feature"
    [ -f "$log" ] || { echo "did not run"; return; }
    if grep -qE "$(line "$t" skipped)" "$log"; then echo skipped
    elif grep -qE "$(line "$t" failed)" "$log"; then echo failed
    elif grep -qE "$(line "$t" passed)" "$log"; then echo passed
    else echo "did not run"; fi
}

# K: the quarantined features that failed
allowed=0
for n in "$@"; do
    if quarantined "$n" >/dev/null && [ "$(result_of "$n")" = failed ]; then allowed=$((allowed + 1)); fi
done

bad=0
if [ ! -f "$log" ]; then
    echo "::error::$log does not exist: the test step did not run"
    bad=1
fi

if [ "$allowed" = 1 ]; then failures="1 failure"; else failures="$allowed failures"; fi
if [ "$count" = 1 ]; then ran="Executed 1 test, with $failures"; else ran="Executed $count tests, with $failures"; fi
if [ -f "$log" ]; then
    if ! grep -qE "$ran" "$log"; then
        echo "::error::the log has no '$ran'"
        bad=1
    fi
    # a run with more failures than the quarantined features that failed
    if grep -oE "Executed [0-9]+ tests?, with [0-9]+ failures?" "$log" | awk -v k="$allowed" '{ if ($(NF-1) + 0 > k) f = 1 } END { exit !f }'; then
        echo "::error::a test run in the log reports more failures than the $allowed quarantined feature(s) that failed"
        bad=1
    fi
    # the gui runs xcodebuild -only-testing for these features alone: every Executed line must be the one
    if [ "$mode" = gui ] && grep -E "Executed [0-9]+ tests?" "$log" | grep -qv "$ran"; then
        echo "::error::the log has an 'Executed N tests' line other than '$ran'"
        bad=1
    fi
fi

# Print why a feature is not proved: its XCTest failure lines (at most 15), or, when the log has no `Test Case` line at all (a crash
# or timeout before the test started), the log's last 40 lines and the crash markers.  Output goes to the job log; the caller also
# adds it to the step summary.
explain() {
    local t=$1 ev
    [ -f "$log" ] || return 0
    if grep -qE "Test [Cc]ase " "$log"; then
        ev=$(grep -E "error: -\[.*$t|XCTAssert|failed - |Test [Cc]ase '.*$t.*' (failed|skipped)" "$log" | head -15)
        [ -n "$ev" ] || ev="(no XCTest failure line for $t in the log)"
    else
        ev=$(tail -40 "$log"; echo "--- crash markers ---"
             grep -E "Testing failed|\*\* TEST FAILED \*\*|Restarting after unexpected exit|crashed" "$log" | head -15)
    fi
    printf '%s\n' "$ev"
}

rows=""
details=""
tailout=""    # failure output, printed after the passed lines so the end of the job log shows it
failed_names=""
for n in "$@"; do
    t="test$(echo "${n:0:1}" | tr a-z A-Z)${n:1}Feature"
    result=$(result_of "$n")
    if [ "$result" = failed ] && q=$(quarantined "$n"); then
        ev=$(explain "$t")
        echo "::warning::$n: failed (quarantined: ${q#*|}, ticket ${q%%|*})${ev:+ -- $(printf '%s' "$ev" | head -5 | tr '\n' ' ' | cut -c1-600)}"
        tk=${q%%|*}; case "$tk" in needed) tk="no ticket yet" ;; *) tk="#$tk" ;; esac
        rows="$rows| $n | ⚠ failed (quarantined, $tk) |"$'\n'
        continue
    fi
    # cli only: the feature started, XCTest reports a green run (checked above) and nothing for it failed or skipped, but its output,
    # including the passed line, never reached the log (task #2613): accept with a warning
    if [ "$mode" = cli ] && [ "$result" = "did not run" ] && [ -f "$log" ] && [ "$bad" = 0 ] \
        && grep -qE "Test Case '.*$t' started" "$log"; then
        echo "::warning::$n: $t started and the run reports '$ran', but its passed line is missing from $log"
        result="passed (pass line missing)"
    fi
    if [ "$result" != passed ] && [ "$result" != "passed (pass line missing)" ]; then
        ev=$(explain "$t")
        tailout="$tailout::error::$n: $result ($t is not shown as passed in $log)${ev:+ -- $(printf '%s' "$ev" | head -15 | tr '\n' ' ' | cut -c1-900)}"$'\n'
        failed_names="$failed_names${failed_names:+, }$n ($result)"
        if [ -n "$ev" ]; then
            tailout="$tailout---- $n: failure evidence ----"$'\n'"$ev"$'\n'"---- end $n ----"$'\n'
            details="$details"$'\n'"**$n**"$'\n\n```\n'"$ev"$'\n```\n'
        fi
        bad=1
    else
        echo "== $n: passed"
    fi
    if [ "$result" = passed ]; then mark="✅ passed"; elif [ "$result" = "passed (pass line missing)" ]; then mark="⚠️ $result"; else mark="❌ $result"; fi
    rows="$rows| $n | $mark |"$'\n'
done

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
        echo "### Feature results"
        echo
        echo "| feature | result |"
        echo "| --- | --- |"
        printf '%s' "$rows"
        printf '%s\n' "$details"
        echo
    } >> "$GITHUB_STEP_SUMMARY"
fi

# the failures last: the end of the job log is what the base-branch watch captures
[ -z "$tailout" ] || printf '%s' "$tailout"
if [ -n "$failed_names" ]; then
    echo "FAILED: $failed_names"
elif [ "$bad" != 0 ]; then
    echo "FAILED: log checks (see ::error:: above)"
fi

exit "$bad"
