#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Builds Horizon Review, assembles and signs its app bundle and puts it in ~/Applications (README.md here).
#
#   horizon_review/install.sh [--no-install]
#
# --no-install stops after signing and prints the bundle's path (the last line of stdout).
# HORIZON_REVIEW_SIGN_IDENTITY names the certificates to sign with (default "Apple Development"; "-" is ad hoc).
# The app is never launched from here.
set -euo pipefail

install=1
for arg in "$@"; do
  case "$arg" in
    --no-install) install=0 ;;
    *) echo "usage: $0 [--no-install]" >&2; exit 2 ;;
  esac
done

here="$(cd "$(dirname "$0")" && pwd)"
name="Horizon Review"
executable="HorizonReview"

mason="$(command -v mason || true)"
[ -n "$mason" ] || mason="$HOME/.config/mason/bin/mason"
build=(swift build -c release --package-path "$here")
if [ -x "$mason" ]; then
  "$mason" run --needs compile -- "${build[@]}" >&2
else
  "${build[@]}" >&2
fi
products="$("${build[@]}" --show-bin-path)"

app="$here/.build/app/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$here/Info.plist" "$app/Contents/Info.plist"
cp "$products/$executable" "$app/Contents/MacOS/$executable"

# The first matching certificate that can sign, by hash: a name that matches two certificates is ambiguous to
# codesign (as usable_identity in .mason/scripts/xcodebuild-signed.sh).
usable_identity() {
  local hash probe found=""
  probe=$(mktemp "${TMPDIR:-/tmp}/horizon-review-probe.XXXXXX") || return 1
  printf '#!/bin/sh\n' > "$probe"
  for hash in $(/usr/bin/security find-identity -v -p codesigning 2>/dev/null | grep -F "$1" | awk '{print $2}'); do
    if /usr/bin/codesign --force --sign "$hash" "$probe" >/dev/null 2>&1; then found="$hash"; break; fi
  done
  rm -f "$probe"
  [ -n "$found" ] && echo "$found"
}

wanted="${HORIZON_REVIEW_SIGN_IDENTITY:-Apple Development}"
identity="-"
if [ "$wanted" != "-" ]; then
  identity="$(usable_identity "$wanted" || true)"
  if [ -z "$identity" ]; then
    echo "warning: no usable '$wanted' identity (none installed, or its keychain is locked); signing ad hoc." >&2
    echo "warning: macOS will ask for permissions again after every install." >&2
    identity="-"
  fi
fi
/usr/bin/codesign --force --sign "$identity" "$app" >&2
/usr/bin/codesign --verify --strict "$app" >&2

if [ "$install" = 0 ]; then
  echo "$app"
  exit 0
fi

# Quit a running copy: its bundle is about to be replaced.
running() { /usr/bin/pgrep -x -U "$(id -u)" "$executable" >/dev/null 2>&1; }
if running; then
  echo "quitting the running $name" >&2
  /usr/bin/pkill -x -U "$(id -u)" "$executable" || true
  for _ in $(seq 1 50); do
    running || break
    /bin/sleep 0.2
  done
  if running; then
    echo "error: $name is still running; quit it and run this again" >&2
    exit 1
  fi
fi

destination="$HOME/Applications/$name.app"
mkdir -p "$HOME/Applications"
# Copy beside the old one first, so a failed copy leaves the installed app as it was.
staged="$destination.new"
rm -rf "$staged"
/usr/bin/ditto "$app" "$staged"
rm -rf "$destination"
mv "$staged" "$destination"
echo "$destination"
