#!/bin/bash
# Re-packs a jpackage-built .deb so the bundled native binaries are executable.
#
# jpackage installs everything under lib/app/resources as plain data (mode 644), so the shipped
# .deb had /opt/star/lib/app/resources/{stard,ffmpeg,ffprobe} unexecutable: DaemonProcess then
# cannot start the engine at all, and every Linux user gets "engine stopped". Compose exposes no
# jpackage --resource-dir (where a postinst or modes could be set), so fix the finished package.
#
# jpackage also writes Depends without versions, so dpkg would install the package on a system whose
# glibc is too old for stard. Set the libc6 floor from the binaries the package ships.
#
# Its library scan cannot be relied on to have read stard (mode 644 at that point), so add what
# dpkg-shlibdeps finds for the bundled binaries. The JRE's libraries stay jpackage's business.
#
# Usage: packaging/fix-deb-modes.sh <file.deb>     (rewrites it in place)
set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")/../../scripts" && pwd)"
FLOOR_SCRIPT="$SCRIPTS/deb-glibc-floor.sh"
DEPENDS_SCRIPT="$SCRIPTS/deb-shlib-depends.sh"
DEB="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
command -v dpkg-deb >/dev/null || { echo "fix-deb-modes: dpkg-deb not found, leaving $DEB unchanged" >&2; exit 0; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

dpkg-deb -R "$DEB" "$TMP/pkg"

fixed=0
bins=()
while IFS= read -r res; do
  for f in stard ffmpeg ffprobe; do
    if [ -f "$res/$f" ]; then chmod 755 "$res/$f"; bins+=("$res/$f"); fixed=$((fixed + 1)); fi
  done
done < <(find "$TMP/pkg" -type d -path '*/lib/app/resources')

[ "$fixed" -gt 0 ] || { echo "fix-deb-modes: no bundled binaries found in $DEB" >&2; exit 1; }

deps="$(bash "$DEPENDS_SCRIPT" "${bins[@]}")"
bash "$DEPENDS_SCRIPT" --merge-control "$TMP/pkg/DEBIAN/control" "$deps"
# Last, so that the floor is what libc6 ends up with.
floor="$(bash "$FLOOR_SCRIPT" "$TMP/pkg")"
bash "$FLOOR_SCRIPT" --set-control "$TMP/pkg/DEBIAN/control" "$floor"
echo "fix-deb-modes: $(grep '^Depends:' "$TMP/pkg/DEBIAN/control")"

# xz rather than the build host's default (zstd): readable by every dpkg a user might have.
dpkg-deb --build --root-owner-group -Zxz "$TMP/pkg" "$TMP/fixed.deb" >/dev/null
mv "$TMP/fixed.deb" "$DEB"
echo "fix-deb-modes: made $fixed bundled binaries executable in $(basename "$DEB")"
