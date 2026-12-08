#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Worktree setup (an extension step; starpipe's ARTIFACT_LINKS). star's gitignored build artifacts
# (OpenCV, the decision trees, sample videos and the bundled ffmpeg) exist only in the main checkout,
# so a worktree gets each by symlink. Run in the worktree. The main checkout is where the shared git
# directory lives; override with STAR_MAIN_CHECKOUT.
#
# A MASON node's slot (a snapshot with no main checkout of star) has nothing to link from. There the
# artifacts come from a directory set up once on the node: STAR_ARTIFACTS, else
# /Volumes/rp/git/star-artifacts, laid out like the main checkout (opencv/lib, opencv/include,
# StarDecisionTrees/{lib,include}/release/macos, wgpu/macos-universal, external_binaries/bin) and built
# for the node's own architecture and Swift (a .swiftmodule only loads in the compiler that wrote it;
# docs/decisions/1129). A link that directory lacks is skipped with a note, not an error, because a node
# runs only suites that do not use it (gui/videos, opencv2.framework).
# Fails (exit 1) when a link cannot be made, and says which. A path that is already right is left alone.
set -euo pipefail
links=(
  opencv/include
  opencv/lib
  opencv/opencv2.framework
  StarDecisionTrees/include
  StarDecisionTrees/lib
  gui/videos
  external_binaries/bin
)
# Linked only when the main checkout has it: wgpu-native comes from wgpu/fetch.sh, and a machine
# without it builds StarCpp's wgpu backend as stubs (StarCpp/Package.swift).
arch=$(uname -m); [ "$arch" = arm64 ] && arch=aarch64
case "$(uname -s)" in
  Darwin) optional=("wgpu/macos-universal") ;;   # StarCpp links the universal library on every Mac
  Linux) optional=("wgpu/linux-$arch") ;;
  *) optional=() ;;
esac
here=$(pwd -P)
main=${STAR_MAIN_CHECKOUT:-}
if [ -z "$main" ]; then
  common=$(git rev-parse --path-format=absolute --git-common-dir)
  main=$(dirname "$common")
fi
main=$(cd "$main" && pwd -P)
node_dir=${STAR_ARTIFACTS:-/Volumes/rp/git/star-artifacts}
lenient=0
if [ -z "${STAR_MAIN_CHECKOUT:-}" ] && [ ! -e "$main/opencv/lib" ] && [ -d "$node_dir/opencv/lib" ]; then
  main=$(cd "$node_dir" && pwd -P)
  lenient=1
  echo "link-artifacts: no artifacts in the checkout's parent; using $main"
fi
if [ "$main" = "$here" ]; then echo "link-artifacts: this is the main checkout; nothing to link"; exit 0; fi
bad=0
for rel in "${links[@]}"; do
  src="$main/$rel"
  dst="$here/$rel"
  if [ ! -e "$src" ]; then
    if [ "$lenient" = 1 ]; then echo "link-artifacts: skipping $rel ($src does not exist)"; continue; fi
    echo "link-artifacts: $src does not exist in the main checkout" >&2; bad=1; continue
  fi
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then continue; fi
  # ensure-decision-trees-debug.sh turns these two into real directories (the Debug build is written
  # there, never through a link into the shared copy). That is the checkout's own, not in the way.
  case "$rel" in StarDecisionTrees/lib|StarDecisionTrees/include)
    if [ -d "$dst" ] && [ ! -L "$dst" ]; then continue; fi ;;
  esac
  if [ -e "$dst" ] || [ -L "$dst" ]; then echo "link-artifacts: $dst is in the way" >&2; bad=1; continue; fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst"
  echo "link-artifacts: $rel"
done
for rel in ${optional[@]+"${optional[@]}"}; do
  src="$main/$rel"
  dst="$here/$rel"
  [ -e "$src" ] || continue
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then continue; fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then echo "link-artifacts: $dst is in the way" >&2; bad=1; continue; fi
  ln -s "$src" "$dst"
  echo "link-artifacts: $rel"
done
exit $bad
