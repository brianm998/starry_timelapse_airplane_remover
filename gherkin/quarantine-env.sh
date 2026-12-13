#!/usr/bin/env bash
# Prints the quarantine set of one client on one OS, one `feature|ticket|reason` per line, the form STAR_GHERKIN_QUARANTINE takes
# (run-desktop-features.sh, summarize-desktop-features.sh, prove-xctest-features.sh).
#
#   gherkin/quarantine-env.sh <mac-gui|desktop|cli> <linux|windows|macos>      (the OS in any case: $RUNNER_OS works)
#
# Reads gherkin/quarantine.json (or $STAR_GHERKIN_QUARANTINE_FILE); an entry without "os" is quarantined on every OS.
set -eu
[ $# -eq 2 ] || { echo "usage: $0 <mac-gui|desktop|cli> <linux|windows|macos>" >&2; exit 2; }
file=${STAR_GHERKIN_QUARANTINE_FILE:-$(dirname "$0")/quarantine.json}
os=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
jq -r --arg c "$1" --arg os "$os" '
  (.[$c] // {}) | to_entries[]
  | select((.value.os // ["linux","windows","macos"]) | index($os))
  | "\(.key)|\(.value.ticket)|\(.value.reason | gsub("[\n|]"; " "))"' "$file"
