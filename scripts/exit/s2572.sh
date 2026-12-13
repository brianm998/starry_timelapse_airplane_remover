#!/usr/bin/env bash
# s2572 exit check for task #2613: prove-xctest-features.sh synthetic-log cases, setvbuf, docs.
set -u
cd "$(dirname "$0")/../.."
S=gherkin/prove-xctest-features.sh
bash -n $S || exit 1
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mk() { # name, video-line, executed-line
  { echo "Test Case 'X.testAFeature' started."; echo "Test Case 'X.testAFeature' passed (1 seconds)."
    echo "Test Case 'X.testVideoFeature' started."; [ -n "$2" ] && echo "$2"; echo "$3"; } > "$d/$1"; }
fail=0
chk() { # name, expected exit, mode
  out=$(bash $S "${3:-cli}" "$d/$1" a video 2>&1); rc=$?
  [ "$rc" = "$2" ] || { echo "FAIL $1: rc=$rc want $2"; echo "$out"; fail=1; }
  [ -z "${4:-}" ] || echo "$out" | grep -q "$4" || { echo "FAIL $1: no '$4'"; fail=1; }
}
mk ok "Test Case 'X.testVideoFeature' passed (1 seconds)." "Executed 2 tests, with 0 failures (0 unexpected)"
mk miss "" "Executed 2 tests, with 0 failures (0 unexpected)"
mk bad "" "Executed 2 tests, with 1 failure (1 unexpected)"
mk failed "Test Case 'X.testVideoFeature' failed (1 seconds)." "Executed 2 tests, with 0 failures (0 unexpected)"
mk skipped "Test Case 'X.testVideoFeature' skipped (1 seconds)." "Executed 2 tests, with 0 failures (0 unexpected)"
printf "Executed 2 tests, with 0 failures\n" > "$d/nostart"
chk ok 0; chk miss 0 cli "::warning::"; chk bad 1 cli "::error::"; chk nostart 1 cli "::error::"
chk failed 1; chk skipped 1; chk miss 1 gui "::error::"
grep -q 'fflush(nil)' cli/Tests/GherkinTests/CliFeatureRunner.swift || { echo "FAIL fflush"; fail=1; }
grep -q '^Summary:' docs/stages/s2572.md || { echo "FAIL stage note"; fail=1; }
[ -f docs/decisions/2347-gherkin-cli-video-pass-line-lost.md ] || { echo "FAIL decision"; fail=1; }
[ $fail = 0 ] && echo "s2572 ok"; exit $fail
