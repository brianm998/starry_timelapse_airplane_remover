#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Line coverage of star's five targets (docs/test-coverage.md). Each target's unit tests run instrumented,
# and scripts/ci/coverage_report.py keeps the target's own sources.
#
#   scripts/ci/coverage.sh [starcore] [cli] [daemon] [gui] [desktop]     (default: all five)
#
# Heavy: on this Mac queue it in masond, as
#   pipeline/bin/starpipe heavy -- scripts/ci/coverage.sh
# Writes <target>.lcov, <target>.json and summary.md under .build/coverage/. A target whose tests or export
# fail leaves no result; the others still run, and the exit status is 1.
# The gui runs starTests only, through .mason/scripts/gui-tests.sh: nothing appears on screen.
# STAR_COVERAGE_OUT overrides the output directory.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
root=$(pwd -P)
# This Mac cannot run the GPU median merge (CLAUDE.md).
export STAR_USE_GPU_FOR_MERGE=0
all="starcore cli daemon gui desktop"
targets=${*:-$all}
for t in $targets; do
  case " $all " in
    *" $t "*) ;;
    *) echo "coverage: unknown target $t (one of: $all)" >&2; exit 64 ;;
  esac
done

out=${STAR_COVERAGE_OUT:-$root/.build/coverage}
mkdir -p "$out" || exit 1
rm -f "$out/summary.md"
for t in $targets; do rm -f "$out/$t.lcov" "$out/$t.json" "$out/$t.raw.lcov"; done
commit=$(git rev-parse --short HEAD) || exit 1
git diff --quiet HEAD || commit="$commit+changes"

report() { python3 -I "$root/scripts/ci/coverage_report.py" "$@"; }

convert() { # target --lcov|--jacoco input
  report convert --target "$1" --root "$root" --out "$out" --commit "$commit" "$2" "$3"
}

# llvm-cov export of the given binaries against one profile, then the summary of one target.
export_llvm() { # target profdata binary...
  local target=$1 profile=$2 first=$3 b
  shift 3
  local objects=()
  for b in "$@"; do objects+=(-object "$b"); done
  xcrun llvm-cov export -format=lcov -instr-profile="$profile" "$first" ${objects[@]+"${objects[@]}"} \
    >"$out/$target.raw.lcov" || return 1
  convert "$target" --lcov "$out/$target.raw.lcov" || return 1
  rm -f "$out/$target.raw.lcov"
}

swift_package() { # target package-dir [extra swift-test arguments]
  local target=$1 pkg=$2 flags profile bin b
  shift 2
  flags=(--disable-build-manifest-caching --package-path "$pkg")
  # Where https is refused, resolve from seeded repositories and stay off the network (docs/decisions/1425).
  if ! swift package --package-path "$pkg" resolve; then
    bash .mason/scripts/seed-swiftpm.sh "$pkg" || return 1
    flags+=(--skip-update)
  fi
  # An earlier run's profiles would be merged into, or stand in for, this one's.
  if [ -d "$pkg/.build" ]; then
    find "$pkg/.build" -type d -name codecov -prune -exec rm -rf {} + || return 1
  fi
  swift test "${flags[@]}" --enable-code-coverage "$@" || return 1
  profile=$(swift test "${flags[@]}" --show-codecov-path) || return 1
  profile="$(dirname "$profile")/default.profdata"
  [ -f "$profile" ] || { echo "coverage: $target: no profile at $profile" >&2; return 1; }
  bin=$(swift build "${flags[@]}" --show-bin-path) || return 1
  local binaries=()
  for b in "$bin"/*.xctest/Contents/MacOS/*; do
    if [ -f "$b" ] && [ -x "$b" ]; then binaries+=("$b"); fi
  done
  [ ${#binaries[@]} -gt 0 ] || { echo "coverage: $target: no test bundle under $bin" >&2; return 1; }
  # The executable holds code the test bundle may not link.
  for b in "$bin/star" "$bin/stard"; do
    if [ -f "$b" ] && [ -x "$b" ]; then binaries+=("$b"); fi
  done
  export_llvm "$target" "$profile" "${binaries[@]}"
}

run_starcore() { swift_package starcore StarCore; }
# GherkinTests run the built binary as a subprocess; the suite (test-cli) skips them too.
run_cli() { swift_package cli cli --skip GherkinTests; }
# A process per test, as the daemon's suite runs it: in one process FullSizeGateTests' timed waits fail.
run_daemon() { swift_package daemon daemon --parallel --num-workers 4; }

run_gui() {
  local dd="$out/gui-dd" app binary
  rm -f "$dd/gui-tests.profraw" "$dd/gui-tests.profdata"
  # The new derived data has no copy of the app's remote packages. Seed it, so that where https is refused
  # the gui build need not clone them (docs/decisions/1425); StarCore's pins include the app's.
  bash .mason/scripts/seed-swiftpm.sh StarCore "$dd/SourcePackages" || return 1
  STAR_GUI_COVERAGE=1 STAR_GUI_DD="$dd" .mason/scripts/gui-tests.sh || return 1
  [ -f "$dd/gui-tests.profraw" ] || { echo "coverage: gui: the tests wrote no profile" >&2; return 1; }
  xcrun llvm-profdata merge -sparse "$dd/gui-tests.profraw" -o "$dd/gui-tests.profdata" || return 1
  app="$dd/Build/Products/Debug/Star.app/Contents/MacOS"
  # A debug build keeps the app's code in a dylib beside a stub executable.
  binary="$app/Star.debug.dylib"
  [ -f "$binary" ] || binary="$app/Star"
  export_llvm gui "$dd/gui-tests.profdata" "$binary"
}

run_desktop() {
  local build="$root/star-desktop/build"
  local xml="$build/reports/jacoco/test/jacocoTestReport.xml"
  rm -f "$xml" "$build/jacoco/test.exec"
  JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}" \
    star-desktop/gradlew -p star-desktop test --rerun jacocoTestReport -Pstar.coverage --no-daemon || return 1
  [ -f "$xml" ] || { echo "coverage: desktop: no report at $xml" >&2; return 1; }
  convert desktop --jacoco "$xml"
}

# OpenCV, the decision trees and the gui's videos are links into the main checkout.
bash .mason/scripts/link-artifacts.sh || echo "coverage: link-artifacts failed; building anyway" >&2

failed=""
for t in $targets; do
  echo "coverage: === $t ==="
  if ! "run_$t"; then
    rm -f "$out/$t.lcov" "$out/$t.json" "$out/$t.raw.lcov"
    failed="$failed $t"
  fi
done

report summary --root "$root" --out "$out" || exit 1
echo "coverage: summary in $out/summary.md"
if [ -n "$failed" ]; then
  echo "coverage: FAILED:$failed" >&2
  exit 1
fi
