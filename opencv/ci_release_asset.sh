#!/bin/bash
#
# The release-asset tier of CI's OpenCV lookup (.github/workflows/opencv.yml). An OpenCV build made on any
# branch, a PR included, is saved as an asset of the `opencv-prebuilt` pre-release, so every later run finds it:
# actions/cache entries made by a PR are visible to that PR only.
#
#   ci_release_asset.sh download <asset-prefix> <os-dir> <sentinel-lib>   exit 0: opencv/lib/<os-dir> and
#                                                                         opencv/include restored; 1: failed (download error after
#                                                                         retries, or a bad tarball); 3: no such asset, or one not recorded in prebuilt-sha256.txt / with another hash
#   ci_release_asset.sh upload   <asset-prefix> <os-dir> <sentinel-lib>   create the release if absent, then
#                                                                         upload (--clobber: a racing build is harmless)
#   ci_release_asset.sh exists   <asset-prefix> <os-dir> <sentinel-lib>   exit 0: the release has the asset; 3: it
#                                                                         does not (or there is no release yet); 1: error
#
# Branch tier (#2504): a branch that changes opencv/build.sh or release.sh has a key no develop asset matches yet.
# The key is built once, in its own job, and kept in a second pre-release, `opencv-branch-prebuilt`, which the
# develop-only upload rule above does not cover, so the branch's other runs restore it instead of building:
#
#   ci_release_asset.sh branch-download <prefix> <os-dir> <sentinel>   as download; the hash is the sidecar asset
#                                                                      <asset>.sha256 of the same release (the key is new,
#                                                                      so prebuilt-sha256.txt cannot list it); 3: missing
#   ci_release_asset.sh branch-upload   <prefix> <os-dir> <sentinel>   any ref may upload; the develop push still
#                                                                      publishes the permanent asset via opencv.yml
#   ci_release_asset.sh branch-exists   <prefix> <os-dir> <sentinel>   exit 0: the branch release OR the develop
#                                                                      release has the asset; 3: neither
#
# The asset is <asset-prefix>-<cache_key.sh>.tar.gz. The prefix is the actions/cache key prefix (it encodes
# the runner image and, on Windows, the MSVC toolset), so a changed toolchain never matches an old asset.
# Needs GH_TOKEN and GITHUB_REPOSITORY (set by Actions) and the gh CLI. This file is deliberately not part of
# cache_key.sh's digest: editing it does not invalidate a single OpenCV build.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

mode="${1:?mode: download | upload}"
prefix="${2:?asset prefix}"
os_dir="${3:?os dir under lib/}"
sentinel="${4:?library file that proves a complete build}"

tag="opencv-prebuilt"
asset="$prefix-$(./cache_key.sh).tar.gz"

# SHA-256 of a file, whichever tool this runner has (sha256sum on Linux and Git Bash, shasum on macOS).
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    else shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

branch_tag="opencv-branch-prebuilt"

# Does release $1 list the asset? 0 yes, 3 no (or no release), 1 listing error.
listed() {
    local l
    if ! l="$(gh release view "$1" --repo "$GITHUB_REPOSITORY" --json assets --jq '.assets[].name' 2>/dev/null)"; then
        gh release view "$1" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1 && return 1
        return 3
    fi
    printf '%s\n' "$l" | grep -qxF "$asset"
    [ $? -eq 0 ] && return 0 || return 3
}

# Relative archive paths only: GNU tar on Windows reads "C:\..." as host:path.
case "$mode" in
branch-download)
    rm -f "$asset" "$asset.sha256"
    listed "$branch_tag" && lrc=0 || lrc=$?
    if [ "$lrc" = 3 ]; then echo "no $asset in release $branch_tag"; exit 3; fi
    if ! gh release download "$branch_tag" --repo "$GITHUB_REPOSITORY" --pattern "$asset" --pattern "$asset.sha256" --dir . --clobber; then
        rm -f "$asset" "$asset.sha256"
        echo "download of $asset from $branch_tag failed" >&2
        exit 1
    fi
    if [ ! -f "$asset.sha256" ] || [ "$(sha256_of "$asset")" != "$(cut -d' ' -f1 "$asset.sha256")" ]; then
        echo "$asset has no matching $asset.sha256; building instead"
        rm -f "$asset" "$asset.sha256"
        exit 3
    fi
    rm -f "$asset.sha256"
    if tar -xzf "$asset" && [ -f "lib/$os_dir/$sentinel" ] && [ -d include ]; then
        rm -f "$asset"
        echo "restored $asset from $branch_tag"
        exit 0
    fi
    rm -rf "$asset" "lib/$os_dir" include
    exit 1
    ;;
branch-exists)
    for t in "$tag" "$branch_tag"; do
        listed "$t" && rc=0 || rc=$?
        if [ "$rc" = 0 ]; then echo "$asset is in release $t"; exit 0; fi
        [ "$rc" = 1 ] && exit 1
    done
    echo "no $asset in $tag or $branch_tag"
    exit 3
    ;;
branch-upload)
    [ -f "lib/$os_dir/$sentinel" ] || { echo "no lib/$os_dir/$sentinel to upload"; exit 1; }
    tar -czf "$asset" "lib/$os_dir" include
    echo "$(sha256_of "$asset")  $asset" > "$asset.sha256"
    if ! gh release view "$branch_tag" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
        gh release create "$branch_tag" --repo "$GITHUB_REPOSITORY" --prerelease \
            --title "OpenCV prebuilt for branches (CI)" \
            --notes "OpenCV builds of branches that change the OpenCV build scripts (#2504). Safe to delete." \
            || gh release view "$branch_tag" --repo "$GITHUB_REPOSITORY" >/dev/null
    fi
    gh release upload "$branch_tag" "$asset" "$asset.sha256" --repo "$GITHUB_REPOSITORY" --clobber
    rm -f "$asset" "$asset.sha256"
    echo "uploaded $asset to $branch_tag"
    ;;
download)
    rm -f "$asset"
    attempts="${OPENCV_ASSET_ATTEMPTS:-3}"
    pause="${OPENCV_ASSET_RETRY_PAUSE:-5}"
    n=0
    until gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern "$asset" --dir . --clobber; do
        rm -f "$asset"
        n=$((n + 1))
        # a listing that works and lacks the asset means it is really missing: nothing to retry
        if listing="$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json assets --jq '.assets[].name')"; then
            if ! printf '%s\n' "$listing" | grep -qxF "$asset"; then
                echo "no $asset in release $tag"
                exit 3
            fi
        fi
        if [ "$n" -ge "$attempts" ]; then
            echo "download of $asset failed $n times (see gh's error above)" >&2
            exit 1
        fi
        echo "download of $asset failed (attempt $n of $attempts); retrying in ${pause}s" >&2
        sleep "$pause"
    done
    recorded=$(awk -v n="$asset" '$1 !~ /^#/ && $2 == n { print $1; exit }' prebuilt-sha256.txt 2>/dev/null || true)
    if [ -z "$recorded" ]; then
        echo "asset not recorded in opencv/prebuilt-sha256.txt; building instead"
        rm -f "$asset"
        exit 3
    fi
    actual=$(sha256_of "$asset")
    if [ "$actual" != "$recorded" ]; then
        echo "$asset hash mismatch: recorded $recorded, downloaded $actual; building instead"
        rm -f "$asset"
        exit 3
    fi
    if tar -xzf "$asset" && [ -f "lib/$os_dir/$sentinel" ] && [ -d include ]; then
        rm -f "$asset"
        echo "restored $asset"
        exit 0
    fi
    echo "$asset did not unpack to a complete OpenCV; ignoring it"
    rm -rf "$asset" "lib/$os_dir" include
    exit 1
    ;;
exists)
    if ! listing="$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json assets --jq '.assets[].name')"; then
        echo "could not list release $tag (see gh's error above)" >&2
        exit 1
    fi
    if printf '%s\n' "$listing" | grep -qxF "$asset"; then
        echo "$asset is in release $tag"
        exit 0
    fi
    echo "no $asset in release $tag"
    exit 3
    ;;
upload)
    if [ "${GITHUB_REF:-}" != "refs/heads/develop" ] || [ "${GITHUB_EVENT_NAME:-}" != "push" ]; then
        echo "refusing to upload $asset: only a push to develop may (ref ${GITHUB_REF:-unset}, event ${GITHUB_EVENT_NAME:-unset})"
        exit 1
    fi
    [ -f "lib/$os_dir/$sentinel" ] || { echo "no lib/$os_dir/$sentinel to upload"; exit 1; }
    tar -czf "$asset" "lib/$os_dir" include
    if ! gh release view "$tag" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1; then
        # a parallel run may create it first; the view below decides
        gh release create "$tag" --repo "$GITHUB_REPOSITORY" --prerelease \
            --title "OpenCV prebuilt (CI)" \
            --notes "Static OpenCV builds made by CI (.github/workflows/opencv.yml), one asset per OS and opencv/cache_key.sh digest. Not a product release; safe to delete, CI rebuilds what is missing." \
            || gh release view "$tag" --repo "$GITHUB_REPOSITORY" >/dev/null
    fi
    gh release upload "$tag" "$asset" --repo "$GITHUB_REPOSITORY" --clobber
    hash=$(sha256_of "$asset")
    rm -f "$asset"
    echo "uploaded $asset"
    echo "::notice::record in opencv/prebuilt-sha256.txt: $hash  $asset"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
        echo "record in opencv/prebuilt-sha256.txt: \`$hash  $asset\`" >> "$GITHUB_STEP_SUMMARY"
    fi
    ;;
*)
    echo "usage: $0 download|upload|exists|branch-download|branch-upload|branch-exists <asset-prefix> <os-dir> <sentinel-lib>" >&2
    exit 2
    ;;
esac
