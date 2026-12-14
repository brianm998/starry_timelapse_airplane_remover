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

version=$(bash scripts/release-version.sh "$tag")
build=$(bash scripts/release-version.sh --build "$tag")
# Legacy release/X.Y.Z tags retain the scripts' existing build-number defaults.
if [ -n "$build" ] && [[ ! "$build" =~ ^[1-9][0-9]*$ ]]; then
    echo "::error::$tag must have a positive build number"
    exit 1
fi

{
    echo "version=$version"
    echo "build=$build"
    echo "tag=$tag"
    echo "dry_run=$dry_run"
} >> "$GITHUB_OUTPUT"
