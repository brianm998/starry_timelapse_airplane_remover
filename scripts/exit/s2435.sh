#!/usr/bin/env bash
# s2435 exit check for task #2469: the gear stands still in a hidden window; docs name the render wedge.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
grep -q 'LocalWindowShowing.current) return' star-desktop/src/main/kotlin/com/star/desktop/ui/dialogs/ProcessingModal.kt
grep -q 'BUG-006' BUGS.md
grep -q 'hiddenWindowKeepsGearStillAndClockIdle' star-desktop/src/test/kotlin/com/star/desktop/ui/dialogs/ProcessingArtTest.kt
echo ok
