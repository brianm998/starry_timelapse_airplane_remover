#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the mac gui's unit tests (starTests) without `xcodebuild test`, which hangs when
# DTServiceHub's signing certificate has expired. Builds the tests, then launches the app with
# XCTest's injection library. XCTestConfigurationFilePath is set so StarMain hosts the tests in a
# background-only app with no windows. starUITests is never built or loaded.
#
#   .mason/scripts/gui-tests.sh [-only-testing:starTests/<Class>[/<method>]]...
#
# For scripts/ci/coverage.sh: STAR_GUI_COVERAGE=1 builds instrumented (the profile is
# <derived data>/gui-tests.profraw), and STAR_GUI_DD=<absolute path> moves the derived data, so the
# instrumented build does not replace the usual one.
# For scripts/ci/test_impact_map.py, which launches the app once per class: STAR_GUI_BUILD_ONLY=1
# stops after the build, STAR_GUI_SKIP_BUILD=1 runs an earlier build's tests, and STAR_GUI_PROFILE
# replaces the profile's path.
set -euo pipefail
cd "$(dirname "$0")/../.."

filter=""
for a in "$@"; do
  case "$a" in
    -only-testing:starTests/*)
      t="${a#-only-testing:}"
      # -only-testing:Bundle/Class/method becomes XCTest's Bundle.Class/method.
      t="${t/\//.}"
      filter="${filter:+$filter,}$t"
      ;;
    *) echo "gui-tests: only -only-testing:starTests/... is accepted, not $a" >&2; exit 64 ;;
  esac
done

dd="${STAR_GUI_DD:-$PWD/.build/gui-dd}"
coverage=()
if [ "${STAR_GUI_COVERAGE:-0}" = 1 ]; then
  # -skipPackageUpdates: coverage.sh seeds the new derived data's packages, and an update would need the network.
  coverage=(-enableCodeCoverage YES -skipPackageUpdates)
fi
# A checkout that never had the gitignored artifacts (a node's slot, a GitHub runner) still builds:
# - the Debug StarDecisionTrees library is built from the in-repo package unless one is linked in
#   (ensure-decision-trees-debug.sh), and
# - the sample video and the bundled ffmpeg/ffprobe, which no starTests test reads, are left out of the
#   app when their files are missing. Release builds name them in the project and still need them.
optional=()
if [ "${STAR_GUI_SKIP_BUILD:-0}" != 1 ]; then
  bash .mason/scripts/link-artifacts.sh >&2 || echo "gui-tests: link-artifacts failed; building anyway" >&2
  .mason/scripts/ensure-decision-trees-debug.sh >&2
  skip=""
  [ -e gui/videos/11_30_2024-fx3-aurora-topaz-star.mp4 ] || skip="$skip 11_30_2024-fx3-aurora-topaz-star.mp4"
  [ -e external_binaries/bin/ffmpeg ] || skip="$skip ffmpeg"
  [ -e external_binaries/bin/ffprobe ] || skip="$skip ffprobe"
  if [ -n "$skip" ]; then
    echo "gui-tests: not bundling:$skip (files missing)" >&2
    optional=("EXCLUDED_SOURCE_FILE_NAMES=${skip# }")
  fi
fi
# No hardened runtime, so the injection library can load. Test builds only; the signing identity
# (and so the privacy approvals tied to it) is xcodebuild-signed.sh's, unchanged.
if [ "${STAR_GUI_SKIP_BUILD:-0}" != 1 ]; then
  .mason/scripts/xcodebuild-signed.sh -project gui/star.xcodeproj -scheme star -configuration Debug \
    -derivedDataPath "$dd" -destination 'platform=macOS' -only-testing:starTests \
    ${coverage[@]+"${coverage[@]}"} ${optional[@]+"${optional[@]}"} ENABLE_HARDENED_RUNTIME=NO build-for-testing 2>&1
fi
[ "${STAR_GUI_BUILD_ONLY:-0}" != 1 ] || exit 0

app="$dd/Build/Products/Debug/Star.app"
bundle="$app/Contents/PlugIns/starTests.xctest"
dev="${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}/Platforms/MacOSX.platform/Developer"
inject="$dev/usr/lib/libXCTestBundleInject.dylib"
for f in "$app/Contents/MacOS/Star" "$bundle" "$inject"; do
  [ -e "$f" ] || { echo "gui-tests: missing $f" >&2; exit 1; }
done
libs="$dev/Library/Frameworks:$dev/Library/PrivateFrameworks:$dev/usr/lib:$dd/Build/Products/Debug"

log="$dd/gui-tests.log"
# Coverage instrumentation would otherwise write default.profraw into the checkout.
export LLVM_PROFILE_FILE="${STAR_GUI_PROFILE:-$dd/gui-tests.profraw}"
set +e
XCTestConfigurationFilePath="" DYLD_INSERT_LIBRARIES="$inject" DYLD_FRAMEWORK_PATH="$libs" \
  DYLD_LIBRARY_PATH="$libs" XCInjectBundleInto="$app/Contents/MacOS/Star" XCTestBundlePath="$bundle" \
  "$app/Contents/MacOS/Star" ${filter:+-XCTest "$filter"} 2>&1 |
  # The result lines are rewritten into the form `xcodebuild test` prints.
  LC_ALL=C sed -E "s/^Test Case '-\[[^. ]+\.([^ ]+) ([^]]+)\]' (passed|failed|skipped)/Test case '\1.\2()' \3/" |
  tee "$log"
status=${PIPESTATUS[0]}
set -e
# A run that ends without XCTest's passing summary, or that ran nothing, is not a pass.
if [ "$status" -eq 0 ] && ! awk '
    /^Test Suite .(All tests|Selected tests). (passed|failed) at / { verdict = ($0 ~ / passed at /); next }
    verdict != "" && /Executed [0-9]+ tests?,/ { match($0, /Executed [0-9]+/); n = substr($0, RSTART + 9, RLENGTH - 9) }
    END { exit !(verdict == 1 && n > 0) }' "$log"; then
  echo "gui-tests: no passing XCTest summary" >&2
  status=1
fi
exit "$status"
