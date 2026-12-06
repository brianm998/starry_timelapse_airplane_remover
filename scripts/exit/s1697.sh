#!/usr/bin/env bash
# s1697 exit check for task #1741: the dialogs take their poll interval from LocalFreeSpacePollMs and the runner provides read-once.
set -euo pipefail
cd "$(dirname "$0")/../.."
grep -q 'val LocalFreeSpacePollMs' star-desktop/src/main/kotlin/com/star/desktop/ui/dialogs/WorkingLocationSection.kt
grep -q 'LocalFreeSpacePollMs.current' star-desktop/src/main/kotlin/com/star/desktop/ui/dialogs/VideoImportDialog.kt
grep -q 'LocalFreeSpacePollMs provides FREE_SPACE_READ_ONCE' star-desktop/src/gherkinTest/kotlin/com/star/desktop/gherkin/DesktopFeatureRunner.kt
grep -q 'idSaysOneFewerThanNoted' gherkin/steps.json
echo ok
