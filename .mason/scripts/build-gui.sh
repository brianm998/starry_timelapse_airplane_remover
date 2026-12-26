#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# build-gui's build: the Debug app into .build/gui-dd, from a checkout with or without the gitignored artifacts
# (gui-prepare.sh), signed by xcodebuild-signed.sh. No tests, nothing on the display.
set -euo pipefail
cd "$(dirname "$0")/../.."
optional=()
while IFS= read -r a; do optional+=("$a"); done < <(.mason/scripts/gui-prepare.sh)
.mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
  -derivedDataPath .build/gui-dd ${optional[@]+"${optional[@]}"} build

# Compiles the UI tests (starUITests), which the build above leaves out: without this a rename in the app breaks them
# unseen until Gherkin runs on GitHub. build-for-testing only, so no test runs and nothing appears on screen. It builds
# both of the scheme's test bundles, with no -only-testing: a node's xcodebuild shim refuses any argument that names a
# UI test bundle there, compile-only or not.
.mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
  -derivedDataPath .build/gui-dd -destination 'platform=macOS' ${optional[@]+"${optional[@]}"} build-for-testing
echo "UITEST-COMPILE-OK"

# Star.app must carry star's licence and the third-party notices (Copy Bundle Resources, gui/star/Licenses).
# The app is signed and notarized before packaging, so they have to be in the bundle at build time.
app=""
for c in .build/gui-dd/Build/Products/Debug/Star.app gui/DerivedData/Build/Products/Debug/Star.app; do
  [ -d "$c" ] && { app="$c"; break; }
done
[ -n "$app" ] || { echo "LICENSE-CHECK: no built Star.app found" >&2; exit 1; }
for f in COPYING THIRD-PARTY-NOTICES.txt; do
  test -s "$app/Contents/Resources/$f" || { echo "LICENSE-CHECK: $app/Contents/Resources/$f is missing or empty" >&2; exit 1; }
done
