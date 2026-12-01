#!/bin/bash
# Exit check for s1476 (task #1470): the horizon upload lock, which needs WinSDK on Windows, is in its own file,
# so the uploader's `UUID` can only be Foundation's. Then the uploader's tests, on this platform. Windows itself
# is proven by CI. No star run.
set -euo pipefail
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0

fail() { echo "FAIL: $*" >&2; exit 1; }

src=StarCore/Sources/StarCore
uploader=$src/HorizonSubmissionUploader.swift
lock=$src/HorizonUploadLock.swift
test -f "$lock" || fail "$lock is missing"

! grep -qE '^[[:space:]]*import WinSDK' "$uploader" || fail "$uploader imports WinSDK"
awk '/^#if os\(Windows\)/ { win = 1; next }
     /^#(else|endif)/ { win = 0 }
     /^import WinSDK/ { if (win) found = 1; else bad = 1 }
     END { exit !(found && !bad) }' "$lock" || fail "$lock should import WinSDK inside #if os(Windows)"
grep -q '^final class HorizonUploadLock' "$lock" || fail "$lock does not declare HorizonUploadLock"
if sed 's|//.*||' "$lock" | grep -qw 'UUID'; then fail "$lock uses UUID, which WinSDK makes ambiguous"; fi
declared=$(grep -rlE 'class HorizonUploadLock\b' "$src" | wc -l | tr -d ' ')
[ "$declared" = 1 ] || fail "HorizonUploadLock is declared in $declared files"

# a fresh worktree may have no network: take the dependencies from this machine's SwiftPM cache
bash .mason/scripts/seed-swiftpm.sh StarCore
(cd StarCore && swift test --skip-update --disable-build-manifest-caching --filter HorizonSubmissionUploader)

echo "s1476 OK"
