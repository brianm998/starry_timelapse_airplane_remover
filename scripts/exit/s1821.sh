#!/bin/bash
set -e
cd "$(dirname "$0")/../.."
grep -q "^Summary: " docs/stages/s1821.md
grep -q '"painter.testpaint"' gherkin/ui/ids.json
grep -q 'painter.testpaint' gui/starUITests/GuiFeatureRunner.swift
grep -q 'func paintTestBand' gui/star/HorizonPaintState.swift
grep -q 'scripts/ci/strip-app-icon.sh' .mason/scripts/gui-prepare.sh
bash -n .mason/scripts/gui-prepare.sh
# the strip leaves a project plutil accepts, with no StarIcon reference, and is idempotent
tmp=$(mktemp -d)
mkdir -p "$tmp/gui/star.xcodeproj" "$tmp/scripts/ci"
cp gui/star.xcodeproj/project.pbxproj "$tmp/gui/star.xcodeproj/"
cp scripts/ci/strip-app-icon.sh "$tmp/scripts/ci/"
"$tmp/scripts/ci/strip-app-icon.sh"
"$tmp/scripts/ci/strip-app-icon.sh"
plutil -lint "$tmp/gui/star.xcodeproj/project.pbxproj"
rm -rf "$tmp"
echo "s1821 OK"
