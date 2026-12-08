#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Makes sure the Debug StarDecisionTrees library and Swift module the mac gui's Debug configuration
# links (StarDecisionTrees/{lib,include}/debug/macos) exist, building them from the in-repo package
# with StarDecisionTrees/build_debug_lib.sh when they do not. Run in a checkout; any directory.
#
# - A library that is already there is used as it is when it came in through a symlink
#   (link-artifacts.sh, from the main checkout or a node's artifacts directory): it is not ours to
#   rebuild, and nothing is ever written through such a link.
# - A library built here is rebuilt only when it, or its module, is missing or older than the package
#   sources (Package.swift, makeList.pl, build_debug_lib.sh, Sources/**).
# - Before building, any symlink on the way to the output (lib, include, debug) is replaced by a real
#   directory whose entries link to the same things, so the release build stays reachable and the
#   build writes only into this checkout.
# Host architecture only. macOS only: other platforms have no gui.
set -euo pipefail
[ "$(uname -s)" = Darwin ] || exit 0
cd "$(dirname "$0")/../../StarDecisionTrees"

lib=lib/debug/macos/libStarDecisionTrees.a
mod=include/debug/macos/StarDecisionTrees.swiftmodule

# Is this path reached through a symlink anywhere along it?
via_link() {
  local p="" part
  for part in ${1//\// }; do
    p="${p:+$p/}$part"
    [ -L "$p" ] && return 0
  done
  return 1
}

if [ -e "$lib" ] && [ -e "$mod" ]; then
  if via_link "$lib" || via_link "$mod"; then
    echo "ensure-decision-trees-debug: using the linked Debug StarDecisionTrees"
    exit 0
  fi
  # In CI the library comes from actions/cache, restored after checkout wrote the sources, so every source
  # looks newer than it. The cache key hashes exactly these sources, so a restored library is current.
  if [ "${GITHUB_ACTIONS:-}" = true ] || [ "${STAR_DT_CACHE_TRUSTED:-}" = 1 ]; then
    echo "ensure-decision-trees-debug: Debug StarDecisionTrees is up to date (restored from cache)"
    exit 0
  fi
  stale=$(find Package.swift makeList.pl build_debug_lib.sh Sources \( -type f -o -type l \) \
    \( -newer "$lib" -o -newer "$mod" \) -print -quit)
  if [ -z "$stale" ]; then
    echo "ensure-decision-trees-debug: Debug StarDecisionTrees is up to date"
    exit 0
  fi
  echo "ensure-decision-trees-debug: $stale is newer than the Debug library; rebuilding"
else
  echo "ensure-decision-trees-debug: no Debug StarDecisionTrees; building it (host arch $(uname -m))"
fi

# Replace a symlink at $1 with a real directory holding a link for each of its entries (except
# $2, the one being rebuilt). A leaf ($2 empty) is just removed.
unshare() {
  local path="$1" skip="${2-}" target e
  [ -L "$path" ] || return 0
  target=$(cd "$path" 2>/dev/null && pwd -P) || target=""
  rm "$path"
  [ -n "$skip" ] || return 0
  mkdir "$path"
  [ -z "$target" ] || for e in "$target"/*; do
    [ -e "$e" ] || continue
    [ "$(basename "$e")" = "$skip" ] || ln -s "$e" "$path/$(basename "$e")"
  done
}
for top in lib include; do
  unshare "$top" debug
  [ -d "$top" ] || mkdir "$top"
  unshare "$top/debug" macos
  unshare "$top/debug/macos"
done

./build_debug_lib.sh
[ -e "$lib" ] && [ -e "$mod" ] || { echo "ensure-decision-trees-debug: build left no $lib or $mod" >&2; exit 1; }
echo "ensure-decision-trees-debug: built the Debug StarDecisionTrees"
