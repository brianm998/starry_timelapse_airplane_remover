#!/usr/bin/env bash
set -euo pipefail

if [ "$GITHUB_EVENT_NAME" = workflow_dispatch ]; then
    if [[ ! "$IN_BUILD" =~ ^[1-9][0-9]*$ ]]; then
        echo "::error::build must be a positive integer"
        exit 1
    fi
    tag="release/$IN_VERSION-$IN_BUILD"
    dry_run="$IN_DRY"
    if [ "$dry_run" != true ] && [ "$GITHUB_REF" != "refs/tags/$tag" ]; then
        echo "::error::dispatch a real release on the tag $tag"
        exit 1
    fi
else
    tag="$GITHUB_REF_NAME"
    dry_run=false
fi

if [ "$dry_run" = true ]; then
    if [[ ! "$IN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "::error::version must be X.Y.Z"
        exit 1
    fi
    version="$IN_VERSION"
    build="$IN_BUILD"
    tree_version="${STAR_VERSION_PL_VERSION:-$(cd StarCore && perl version.pl)}"
    echo "::notice::dry run: building $version from a tree at $tree_version; the bump commit exists only for a real build"
else
    version=$(bash scripts/release-version.sh "$tag")
    build=$(bash scripts/release-version.sh --build "$tag")
    # Legacy release/X.Y.Z tags retain the scripts' existing build-number defaults.
    if [ -n "$build" ] && [[ ! "$build" =~ ^[1-9][0-9]*$ ]]; then
        echo "::error::$tag must have a positive build number"
        exit 1
    fi
fi

{
    echo "version=$version"
    echo "build=$build"
    echo "tag=$tag"
    echo "dry_run=$dry_run"
} >> "$GITHUB_OUTPUT"
