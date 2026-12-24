#!/usr/bin/env bash
# Builds horizon_test_bench in release and runs `corpus-eval` into the directory given, on the split given
# (default `all`). Shared by gate.sh, update_baseline.sh (both all) and nightly.py (dev).
# CPU merge only: this Mac cannot run the GPU one.
#
# The build runs in a persistent tree at ${STAR_BUILD_CACHE:-$HOME/.cache/star-build}/horizon-corpus/<KEY>/tree,
# so a fresh worktree does not recompile unchanged local packages (SwiftPM records absolute source paths, so
# only a fixed path can reuse a build). Sources are synced with rsync --checksum, which keeps the mtime of every
# unchanged file. Any cache problem prints one warning and builds in the worktree, as before.
# A precompiled module left stale by a header that changed between trees ("has been modified since the module
# file") makes the script remove that package's .build and build once more from clean; no other failure is retried.
set -euo pipefail
export STAR_USE_GPU_FOR_MERGE=0
out="${1:?usage: run_eval.sh <output directory> [split]}"
split="${2:-all}"
cd "$(dirname "$0")/.."
repo="$PWD"

lockdir=""; tree=""; log=""
release_lock() { [ -n "$lockdir" ] && rmdir "$lockdir" 2>/dev/null || true; lockdir=""; }
trap '[ -n "$log" ] && rm -f "$log"; release_lock' EXIT

# Sets $tree (runs in this shell so the lock is ours to release). Non-zero on any failure.
prepare_tree() {
  local root="${STAR_BUILD_CACHE:-$HOME/.cache/star-build}/horizon-corpus"
  mkdir -p "$root" 2>/dev/null && [ -w "$root" ] || return 1
  local key
  key="$({ cat horizon_test_bench/Package.resolved; uname -m; swift --version 2>&1; } | shasum -a 256 | cut -c1-16)" || return 1
  [ -n "$key" ] || return 1
  local waited=0 limit="${STAR_BUILD_CACHE_LOCK_WAIT_S:-600}"
  until mkdir "$root/$key.lock" 2>/dev/null; do
    [ "$waited" -ge "$limit" ] && return 1
    sleep 1; waited=$((waited + 1))
  done
  lockdir="$root/$key.lock"
  tree="$root/$key/tree"
  mkdir -p "$tree" || return 1
  local d
  for d in horizon_test_bench StarCore StarCpp logging; do
    rsync -a --checksum --delete --exclude .build "$repo/$d/" "$tree/$d/" >&2 || return 1
  done
  # linked artifacts (symlinks), when present
  for d in opencv/include opencv/lib opencv/opencv2.framework StarDecisionTrees/include StarDecisionTrees/lib \
           wgpu/macos-universal external_binaries/bin; do
    if [ -e "$repo/$d" ] || [ -L "$repo/$d" ]; then
      (cd "$repo" && rsync -R -l -a "$d" "$tree/") >&2 || return 1
    fi
  done
  touch "$root/$key" "$root/$key/tree" 2>/dev/null || true
  # keep at most four keys, dropping the least recently used
  local n
  n=$(find "$root" -mindepth 1 -maxdepth 1 -type d ! -name '*.lock' | wc -l)
  while [ "$n" -gt 4 ]; do
    local oldest
    oldest=$(ls -1tr "$root" | grep -v '\.lock$' | grep -vx "$key" | head -1)
    [ -n "$oldest" ] || break
    rm -rf "${root:?}/$oldest"
    n=$((n - 1))
  done
}


if prepare_tree; then
  pkg="$tree/horizon_test_bench"
else
  release_lock
  echo "run_eval.sh: warning: build cache unavailable, building in the worktree" >&2
  pkg="horizon_test_bench"
fi
build=(swift build -c release --disable-build-manifest-caching --package-path "$pkg")
log="$(mktemp)"
status=0
"${build[@]}" 2>&1 | tee "$log" || status=$?
if [ "$status" -ne 0 ]; then
  grep -q 'has been modified since the module file' "$log" || exit "$status"
  echo "run_eval.sh: warning: stale precompiled module, rebuilding from clean" >&2
  rm -rf "${pkg:?}/.build"
  "${build[@]}"
fi
bin="$("${build[@]}" --show-bin-path)"
rm -rf "$out"
STAR_BENCH_SOURCE_DIR="$repo/horizon_test_bench/Sources" "$bin/horizon_test_bench" corpus-eval --split "$split" --out "$out"
