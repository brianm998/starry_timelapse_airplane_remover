#!/bin/bash
# Exit check for s4315 (task #4059): without the macOS 26 icon, fixBundledBinaries fails a release build and only
# warns elsewhere. Runs the real Gradle task on an empty .app with an xcrun stub that fails. macOS only.
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "FAIL: $*" >&2; exit 1; }

apps=star-desktop/build/compose/binaries
[ ! -e "$apps" ] || fail "$apps exists; run from a tree without a packaged app"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp" "$apps"' EXIT
mkdir -p "$tmp/bin" "$apps/main/app/Fake.app/Contents/Resources"
printf '#!/bin/bash\necho "error: stub actool" >&2\nexit 1\n' > "$tmp/bin/xcrun"
chmod +x "$tmp/bin/xcrun"

# run <value of STAR_REQUIRE_MACOS_ICON>; leaves $status and $tmp/out
run() {
  status=0
  (cd star-desktop && PATH="$tmp/bin:$PATH" CI=true STAR_REQUIRE_MACOS_ICON="$1" STAR_SIGN_IDENTITY= \
    ./gradlew fixBundledBinaries --no-daemon -q) > "$tmp/out" 2>&1 || status=$?
}

run true
[ "$status" -ne 0 ] || { cat "$tmp/out"; fail "release build passed without the icon"; }
grep -q 'a release build must have the macOS 26 icon' "$tmp/out" || { cat "$tmp/out"; fail "failed for another reason"; }

run false
[ "$status" -eq 0 ] || { cat "$tmp/out"; fail "a non-release build failed ($status)"; }
grep -q '::warning::fixBundledBinaries' "$tmp/out" || { cat "$tmp/out"; fail "no warning"; }

[ "$(grep -c "STAR_REQUIRE_MACOS_ICON: .*outputs.dry_run == 'false'" .github/workflows/kotlin-client.yml)" -eq 2 ] ||
  fail "the workflow does not set STAR_REQUIRE_MACOS_ICON on both gradle steps"

echo "s4315 OK"
