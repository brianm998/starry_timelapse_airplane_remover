#!/usr/bin/env bash
# s1453 exit check for task #1461: the mac gui job's last ::error:: line names the failed UI tests.
# Reads one workflow and runs the summary on a tiny inline log: no build, no star run, no UI.
set -euo pipefail
cd "$(dirname "$0")/../.."
workflow=.github/workflows/gherkin.yml
script=gherkin/summarize-xctest-failures.sh

job="$(awk '/^  [A-Za-z0-9_-]+:$/ { inside = ($1 == "mac-gui:") } inside' "$workflow")"
step="$(printf '%s\n' "$job" | awk '/^      - name: / { inside = /Failure evidence/ } inside')"
[ "$(printf '%s\n' "$step" | grep -c '::error::[a-z]')" = 1 ] || { echo "FAIL: the evidence step needs exactly one ::error::"; exit 1; }
last="$(printf '%s\n' "$step" | grep -E '^          [^ ]' | grep -v '^          exit 0$' | tail -n 1)"
case "$last" in
  *'echo "::error::'*'$(tail -n 1 "$RUNNER_TEMP/gui-failed-tests.txt")"') ;;
  *) echo "FAIL: the evidence step does not end with the ::error:: line: $last"; exit 1 ;;
esac
printf '%s\n' "$step" | grep -qF "$script gherkin-gui.log > \"\$RUNNER_TEMP/gui-failed-tests.txt\"" \
  || { echo "FAIL: the evidence step does not run the summary"; exit 1; }
printf '%s\n' "$step" | grep -qF "} 2>&1 | LC_ALL=C sed -e 's/::error::/error: /g'" \
  || { echo "FAIL: replayed ::error:: lines are not neutralised"; exit 1; }
printf '%s\n' "$job" | grep -qF 'LC_ALL=C cut -c1-400 | tee "$RUNNER_TEMP/gui-xcresult-summary.txt"' \
  || { echo "FAIL: the xcresult summary lines are not cut"; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/log" <<'LOG'
Test Case '-[starUITests.GeneratedFeatureUITests testUiA]' started.
/p/GuiFeatureRunner.swift:1: error: -[starUITests.GeneratedFeatureUITests testUiA] : failed: boom
Test Case '-[starUITests.GeneratedFeatureUITests testUiA]' failed (1.0 seconds).
** TEST FAILED **
LOG
names="$(/bin/bash "$script" "$tmp/log" | tail -n 1)"
[ "$names" = "FAILED UI TESTS (1): testUiA" ] || { echo "FAIL: last line was: $names"; exit 1; }
echo "s1453 OK: the mac gui job's last error line names the failed UI tests"
