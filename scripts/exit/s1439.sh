#!/usr/bin/env bash
# s1439 exit check for task #1433: the gate workflows cannot hide a failed `swift test` behind `| tee`, and
# CancellableFFmpegTests skip where there is no ffmpeg. No build, no network.
set -euo pipefail
cd "$(dirname "$0")/../.."

# check <workflow> <number of steps that pipe swift test into tee> <how many of them lack shell: bash>
check() {
  awk -v file="$1" -v want="$2" -v allowed="$3" '
    function flush() {
      if (piped) {
        n++
        if (!bash) {
          # only the Linux job (the first StarCore step of pr-gate.yml) may be excused
          if (allowed > 0 && job == "linux" && name == "StarCore tests") excused++
          else { print "FAIL: " file ": step \"" name "\" in job " job " lacks shell: bash"; bad = 1 }
        }
      }
      piped = 0; bash = 0
    }
    /^      - / { flush(); name = $0; sub(/^      - (name: )?/, "", name) }
    /^  [A-Za-z0-9_-]+:/ { flush(); job = $1; sub(/:$/, "", job) }
    /^[ ]*#/ { next }
    /^        shell: bash[ ]*(#.*)?$/ { bash = 1 }
    /swift test.*\|[ ]*tee/ { piped = 1 }
    END {
      flush()
      if (n != want) { print "FAIL: " file ": " n + 0 " steps pipe swift test into tee, expected " want; bad = 1 }
      if (excused + 0 != allowed) { print "FAIL: " file ": " excused + 0 " excused steps, expected " allowed; bad = 1 }
      exit bad
    }
  ' "$1"
}
# pr-gate.yml has three such steps; the Linux StarCore one is the named exception (it crashes on Linux).
check .github/workflows/pr-gate.yml 3 1
check .github/workflows/macos-gate.yml 1 0

t=daemon/Tests/StarDaemonTests/CancellableFFmpegTests.swift
if grep -q 'XCTUnwrap(ffmpeg' "$t"; then echo "FAIL: $t still fails where ffmpeg is absent"; exit 1; fi
grep -q 'XCTSkip(' "$t" || { echo "FAIL: $t does not skip where ffmpeg is absent"; exit 1; }

# what `shell: bash` runs a step with: a failure on the left of the pipe fails the step
if bash --noprofile --norc -eo pipefail -c 'false | tee /dev/null'; then
  echo "FAIL: pipefail did not carry the failure through tee"; exit 1
fi
echo "s1439 OK"
