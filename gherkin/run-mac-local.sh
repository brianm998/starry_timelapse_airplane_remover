#!/usr/bin/env bash
# Runs every macOS Gherkin feature (cli, mac gui, desktop) at one commit on one of our own Macs, the way the macOS jobs of
# .github/workflows/gherkin.yml do (cli-macos, mac-gui, desktop-macos).  See gherkin/README.md, "Proving the macOS features on our
# own Mac".
#
#   gherkin/run-mac-local.sh <sha>
#
# It runs ON the test Mac, in a clone of its own (marked by .git/star-mac-local, which gherkin/mac_local.py makes) that is clean at
# <sha>.  It copies the gitignored artifacts there and, at the end, removes them and puts back the tracked files it changed (the
# project file the icon strip edits, the Package.resolved files).  The mac gui features drive the real mouse and keyboard.
#
# Each client ends with a line `MAC-LOCAL-RESULT <client> <proved|red> <features>`.
# Exit: 0 all three proved, 1 a client is red, 2 it could not be set up (nothing was proved either way), 3 this machine is refused,
# 75 try later (no unlocked console session idle for 30 minutes, or another run holds the lock).

# the legs and cleanup are called by name (run_leg, trap), which shellcheck cannot follow
# shellcheck disable=SC2329,SC2018,SC2019

set -euo pipefail

[ $# -eq 1 ] || { echo "usage: $0 <sha>" >&2; exit 2; }
sha=$1

# Garth is an iMac Pro and overheats
model=$(sysctl -n hw.model)
if [ "$model" = "iMacPro1,1" ]; then echo "run-mac-local: refused: this Mac is an $model" >&2; exit 3; fi

# a non-interactive ssh session has no Homebrew on its PATH
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
artifacts=${STAR_ARTIFACTS:-/Volumes/rp/git/star-artifacts}
# copied from $artifacts; a .swiftmodule among them only loads in the compiler that wrote it (docs/decisions/1129)
copied="opencv/lib opencv/include StarDecisionTrees/lib/release/macos StarDecisionTrees/include/release/macos external_binaries/bin"
work="$root/.test-data/mac-local"
lock="$HOME/.star-mac-local.lock"
idle_s=1800

die() { echo "run-mac-local: $*" >&2; exit 2; }
later() { echo "run-mac-local: try later: $*" >&2; exit 75; }

[ -f .git/star-mac-local ] || die "$root is not a clone of its own (no .git/star-mac-local): this run replaces the artifacts in it"

# The app features need someone's unlocked console session, which nobody has touched for a while
require_idle_console() {
    local idle
    [ "$(stat -f %Su /dev/console)" = "$(id -un)" ] || later "$(id -un) is not logged in at the console"
    if ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then later "the screen is locked"; fi
    idle=$(ioreg -c IOHIDSystem | awk '/"HIDIdleTime"/ { print $NF; exit }')
    case "$idle" in ''|*[!0-9]*) later "the user's idle time cannot be read" ;; esac
    [ $((idle / 1000000000)) -ge "$idle_s" ] || later "the user was active $((idle / 1000000000))s ago (needs ${idle_s}s)"
}

if ! mkdir "$lock" 2>/dev/null; then
    other=$(cat "$lock/pid" 2>/dev/null || true)
    if [ -n "$other" ] && kill -0 "$other" 2>/dev/null; then later "run $other holds $lock"; fi
    rm -rf "$lock"
    mkdir "$lock" || later "$lock could not be taken"
fi
echo $$ > "$lock/pid"

prepared=false
cleanup() {
    if [ "$prepared" = true ]; then
        git checkout -q -- gui/star.xcodeproj/project.pbxproj '*Package.resolved' || true
        # shellcheck disable=SC2086  # a list of paths
        rm -rf $copied gui/videos
    fi
    rm -rf "$lock"
}
trap cleanup EXIT

[ "$(git rev-parse HEAD)" = "$(git rev-parse --verify "$sha^{commit}")" ] || die "the clone is not at $sha"
[ -z "$(git status --porcelain)" ] || die "the clone is not clean at $sha: $(git status --porcelain | head -5)"

require_idle_console
# -d and -i keep an awake display and Mac awake; never -u, which turns a sleeping display on
caffeinate -d -i -w $$ &

for tool in jq swift xcodebuild brew; do command -v "$tool" >/dev/null || die "no $tool on PATH"; done
brew --prefix eigen >/dev/null 2>&1 || die "Eigen is not installed (brew install eigen)"

# Real copies, not links: reading the external volume through a link can raise a permission prompt
prepared=true
for rel in $copied; do
    [ -e "$artifacts/$rel" ] || die "$artifacts/$rel does not exist"
    rm -rf "${root:?}/$rel"
    mkdir -p "$(dirname "$rel")"
    cp -RLp "$artifacts/$rel" "$rel"
done
chmod +x external_binaries/bin/ffmpeg external_binaries/bin/ffprobe

rm -rf "$work" star-desktop/build/gherkin-each
mkdir -p "$work/cli" "$work/artifacts"

names=$(jq -r '.[][]' gherkin/generated/feature-datasets-cli.json gherkin/generated/feature-datasets-mac-gui.json \
    gherkin/generated/feature-datasets-desktop.json | sort -u)
# shellcheck disable=SC2086
test_data/fetch.sh $names gui_splash_video
mkdir -p gui/videos
cp .test-data/gui_splash_video/*.mp4 gui/videos/

# the CPU median merge, in every process and in the app under the UI-test runner
export STAR_USE_GPU_FOR_MERGE=0 TEST_RUNNER_STAR_USE_GPU_FOR_MERGE=0
export STAR_FFMPEG_DIR="$root/external_binaries/bin"

for package in removal_tools trail_tools cli daemon; do
    swift build -c release --disable-build-manifest-caching --package-path "$package"
done

# The cli's `swift test` below rebuilds star with -enable-testing, so the processed fixture's star is set aside first, as CI's
# build-macos does
bin=$(swift build -c release --package-path cli --show-bin-path)
cp "$bin/star" "$work/cli/"
for r in "$bin"/*.bundle "$bin"/*.resources; do if [ -e "$r" ]; then cp -R "$r" "$work/cli/"; fi; done
export STAR_CLI_PATH="$work/cli/star" STAR_UI_FIXTURES="$work/ui-processed" STAR_CLI_BUILD=0
gherkin/ui/make-processed-fixture.sh test_data/test_a7sii_10

scripts/ci/strip-app-icon.sh

features_of() { jq -r 'keys_unsorted | join(" ")' "gherkin/generated/feature-datasets-$1.json"; }
test_name() { echo "test$(echo "${1:0:1}" | tr a-z A-Z)${1:1}Feature"; }

# Each leg runs in a subshell under `set -e`, so any failure in it is that client's red.

cli_leg() {
    local features filters="" f
    features=$(features_of cli)
    for f in $features; do filters="$filters --filter GherkinTests.GeneratedFeatureTests/$(test_name "$f")"; done
    # the cli finds its own built star, not the set-aside one
    unset STAR_CLI_PATH
    export STAR_REMOVAL_REPORTS="$work/artifacts/removal" STAR_GHERKIN_ARTIFACTS="$work/artifacts"
    local tested=0
    # shellcheck disable=SC2086
    swift test -c release -Xswiftc -enable-testing --disable-swift-testing --package-path cli $filters 2>&1 \
        | tee "$work/gherkin-cli.log" || tested=1
    # shellcheck disable=SC2086
    gherkin/prove-xctest-features.sh cli "$work/gherkin-cli.log" $features
    return "$tested"
}

gui_leg() {
    local features only="" f quarantine xctestrun
    features=$(features_of mac-gui)
    for f in $features; do only="$only -only-testing:starUITests/GeneratedFeatureUITests/$(test_name "$f")"; done
    quarantine=$(gherkin/quarantine-env.sh mac-gui macos)
    # the products land in gui/DerivedData whatever -derivedDataPath says; a stale test-run file must not be picked up
    rm -rf gui/DerivedData/Build/Products
    xcodebuild build-for-testing -project gui/star.xcodeproj -scheme star -configuration Release ENABLE_TESTABILITY=YES \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= 2>&1 | tee "$work/gherkin-gui-build.log"
    xctestrun=$(ls gui/DerivedData/Build/Products/*.xctestrun)
    export TEST_RUNNER_STAR_TEST_DATA="$root/.test-data"
    export TEST_RUNNER_STAR_FFMPEG_DIR="$STAR_FFMPEG_DIR"
    export TEST_RUNNER_STAR_CLI_PATH="$STAR_CLI_PATH"
    export TEST_RUNNER_STAR_UI_FIXTURES="$STAR_UI_FIXTURES"
    export TEST_RUNNER_STAR_CLI_BUILD=0
    # shellcheck disable=SC2086
    if ! xcodebuild test-without-building -xctestrun "$xctestrun" -destination 'platform=macOS' $only \
        -resultBundlePath "$work/gherkin-gui.xcresult" 2>&1 | tee "$work/gherkin-gui.log"; then
        # as on GitHub: only tests that ran may fail, and the prove step accepts only quarantined ones
        { [ -n "$quarantine" ] && grep -q 'Executed [0-9]* test' "$work/gherkin-gui.log"; } || return 1
    fi
    # shellcheck disable=SC2086
    STAR_GHERKIN_QUARANTINE="$quarantine" gherkin/prove-xctest-features.sh gui "$work/gherkin-gui.log" $features
}

desktop_leg() {
    local features f ui="" rest="" ran=0 stard
    features=$(features_of desktop)
    for f in $features; do case "$f" in ui*) ui="$ui $f" ;; *) rest="$rest $f" ;; esac; done
    JAVA_HOME=$(.mason/scripts/desktop-java-home.sh)
    export JAVA_HOME
    STAR_GHERKIN_QUARANTINE=$(gherkin/quarantine-env.sh desktop macos)
    export STAR_GHERKIN_QUARANTINE
    export STAR_GHERKIN_ARTIFACTS="$work/artifacts" STAR_HANG_WATCHDOG_SECONDS=360
    scripts/ci/gradle-warm-retry.sh
    stard="$(swift build -c release --package-path daemon --show-bin-path)/stard"
    # the per-feature limits of desktop-macos
    # shellcheck disable=SC2086
    if [ -n "$rest" ]; then STAR_FEATURE_TIMEOUT_SECONDS=2700 gherkin/run-desktop-features.sh "$stard" $rest || ran=1; fi
    # shellcheck disable=SC2086
    if [ -n "$ui" ]; then STAR_FEATURE_TIMEOUT_SECONDS=1200 gherkin/run-desktop-features.sh "$stard" $ui || ran=1; fi
    # shellcheck disable=SC2086
    gherkin/summarize-desktop-features.sh $features
    return "$ran"
}

status=0
results=""
run_leg() {   # run_leg <client> <function>
    local rc count state=proved
    set +e
    (set -e; "$2")
    rc=$?
    set -e
    count=$(jq length "gherkin/generated/feature-datasets-$1.json")
    if [ "$rc" != 0 ]; then state=red; status=1; fi
    results="${results}MAC-LOCAL-RESULT $1 $state $count"$'\n'
}

run_leg cli cli_leg
# the hours since the first look: someone may be back at the Mac
require_idle_console
run_leg mac-gui gui_leg
run_leg desktop desktop_leg

printf '%s' "$results"
exit "$status"
