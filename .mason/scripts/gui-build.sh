#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds the mac gui (Debug, signed) in a checkout that may lack the gitignored artifacts.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(bash .mason/scripts/gui-prepare.sh)
optional=()
[ -z "$out" ] || optional=("$out")
.mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
  -derivedDataPath .build/gui-dd ${optional[@]+"${optional[@]}"} build 2>&1
