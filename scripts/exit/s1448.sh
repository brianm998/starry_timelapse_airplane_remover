#!/usr/bin/env bash
# s1448 exit check for tasks #1433 and #1458: the gate workflows cannot hide a failed `swift test` behind `| tee`,
# CancellableFFmpegTests skip where there is no ffmpeg, and StarCore and stard ask path questions through
# PathStrings.swift (NSString traps on one-character paths on Linux). No build, no network.
set -euo pipefail
cd "$(dirname "$0")/../.."

# check <workflow> <number of steps that pipe swift test into tee>
check() {
  awk -v file="$1" -v want="$2" '
    function flush() {
      if (piped) {
        n++
        if (!bash) { print "FAIL: " file ": step \"" name "\" in job " job " lacks shell: bash"; bad = 1 }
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
      exit bad
    }
  ' "$1"
}
check .github/workflows/pr-gate.yml 3
check .github/workflows/macos-gate.yml 1

t=daemon/Tests/StarDaemonTests/CancellableFFmpegTests.swift
if grep -q 'XCTUnwrap(ffmpeg' "$t"; then echo "FAIL: $t still fails where ffmpeg is absent"; exit 1; fi
grep -q 'XCTSkip(' "$t" || { echo "FAIL: $t does not skip where ffmpeg is absent"; exit 1; }

# what `shell: bash` runs a step with: a failure on the left of the pipe fails the step
if bash --noprofile --norc -eo pipefail -c 'false | tee /dev/null'; then
  echo "FAIL: pipefail did not carry the failure through tee"; exit 1
fi

helper=StarCore/Sources/StarCore/PathStrings.swift
test -f "$helper" || { echo "FAIL: $helper is missing"; exit 1; }
bad='NSString[?)]*\??\.(lastPathComponent|deletingLastPathComponent|pathExtension|deletingPathExtension)'
if grep -rnE "$bad" StarCore/Sources daemon/Sources cli/Sources | grep -v "^$helper:" | grep -vE ':[0-9]+:[[:space:]]*//'; then
  echo "FAIL: use the String path properties of $helper"; exit 1
fi
if grep -q 'Report StarCore test failures' .github/workflows/pr-gate.yml; then
  echo "FAIL: pr-gate.yml still only warns about StarCore failures"; exit 1
fi
echo "s1448 OK"
