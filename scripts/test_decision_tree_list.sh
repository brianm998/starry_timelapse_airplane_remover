#!/bin/bash
# Tests that StarDecisionTrees/makeList.pl writes the committed list, byte for byte, every run.
# The library build runs it first, and cache_key.sh hashes what it writes.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
DT="$HERE/../StarDecisionTrees"
LIST=Sources/StarDecisionTrees/StarDecisionTrees.swift
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/Sources/StarDecisionTrees"
# the script reads only the file names, so empty stand-ins do; the checkout is never written
for f in "$DT"/Sources/StarDecisionTrees/*.swift; do : > "$T/Sources/StarDecisionTrees/$(basename "$f")"; done
fail=0
# Perl's hash order differs from process to process, so a few runs
for run in 1 2 3 4; do
    (cd "$T" && perl "$DT/makeList.pl")
    if cmp -s "$T/$LIST" "$DT/$LIST"; then echo "ok: run $run matches the committed list"
    else echo "FAIL: run $run differs from the committed list"; fail=1; fi
done
exit $fail
