#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# build-gui's build: the Debug app into .build/gui-dd, from a checkout with or without the gitignored artifacts
# (gui-prepare.sh), signed by xcodebuild-signed.sh. No tests, nothing on the display.
set -euo pipefail
cd "$(dirname "$0")/../.."
optional=()
while IFS= read -r a; do optional+=("$a"); done < <(.mason/scripts/gui-prepare.sh)
exec .mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
  -derivedDataPath .build/gui-dd ${optional[@]+"${optional[@]}"} build
