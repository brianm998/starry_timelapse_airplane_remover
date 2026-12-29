#!/bin/bash
# Exit check for s4368 (task #4415): stageAppResources stages StarCore's resource bundle flat, whether the
# bundle beside stard nests its files in Contents/Resources (swiftbuild) or not. Runs the real Gradle task on a
# fake stard and bundle. macOS or Linux. Needs a JDK 21 in JAVA_HOME (.mason/scripts/desktop-java-home.sh).
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "FAIL: $*" >&2; exit 1; }

# The folder is named for the JDK's architecture, not the machine's (an x86_64 JDK runs on Apple silicon).
arch=$("$JAVA_HOME/bin/java" -XshowSettings:properties -version 2>&1 | awk '$1 == "os.arch" { print $3 }')
case "$arch" in
  aarch64) arch=arm64 ;;
  x86_64|amd64) arch=x64 ;;
  *) fail "unsupported JDK architecture '$arch'" ;;
esac
case "$(uname -s)" in
  Darwin) host=macos-$arch ;;
  Linux) host=linux-$arch ;;
  *) fail "unsupported host" ;;
esac
staged=star-desktop/app-resources/$host
[ ! -e "$staged" ] || fail "$staged exists; run from a tree without staged resources"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp" "$staged"' EXIT
mkdir "$tmp/ffmpeg"

# check <name> <directory inside the bundle that holds Localizations/>
check() {
  local bundle="$tmp/$1/StarCore_StarCore.bundle" out="$staged/StarCore_StarCore.resources"
  mkdir -p "$bundle/$2/Localizations"
  echo '{}' > "$bundle/$2/Localizations/en.json"
  if [ "$2" != . ]; then echo '<plist/>' > "$bundle/Contents/Info.plist"; fi
  echo stard > "$tmp/$1/stard"
  rm -rf "$staged"
  (cd star-desktop && ./gradlew stageAppResources -Pstard="$tmp/$1/stard" -Pffmpegdir="$tmp/ffmpeg" --no-daemon -q) \
    > "$tmp/out" 2>&1 || { cat "$tmp/out"; fail "$1: stageAppResources failed"; }
  [ -f "$out/Localizations/en.json" ] || { cat "$tmp/out"; fail "$1: the tables were not staged"; }
  [ ! -e "$out/Contents" ] && [ ! -e "$out/Info.plist" ] || fail "$1: the staged directory is not flat"
}

check nested Contents/Resources
check flat .

echo "s4368 OK"
