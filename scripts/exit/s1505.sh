#!/usr/bin/env bash
# s1505 exit check for task #1503: the gui unit tests leave ~/.star.userprefs.json byte-identical, and the new gui and desktop
# tests pass. Reads the real preferences file only to checksum it.
set -euo pipefail
cd "$(dirname "$0")/../.."
export STAR_USE_GPU_FOR_MERGE=0

prefs="$HOME/.star.userprefs.json"
checksum() { if [ -e "$prefs" ]; then shasum -a 256 "$prefs" | cut -d' ' -f1; else echo absent; fi; }
before="$(checksum)"

mason run --needs test-suite -- .mason/scripts/gui-tests.sh \
  -only-testing:starTests/UserPreferencesTestIsolationTests \
  -only-testing:starTests/UserPreferencesStoreTests \
  -only-testing:starTests/UserPreferencesMergeTests

[ "$(checksum)" = "$before" ] || { echo "FAIL: $prefs changed during the gui tests (or a running star wrote it)"; exit 1; }

JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}" \
  mason run --needs test-suite -- star-desktop/gradlew -p star-desktop test --rerun --no-daemon \
  --tests '*PreferencesTestIsolationTest' --tests '*RecentFromOpenTest' --tests '*LocalPreferences*'

echo "s1505 OK"
