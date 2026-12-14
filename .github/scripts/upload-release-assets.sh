#!/usr/bin/env bash
set -euo pipefail

files=()
missing=0
for asset in "$@"; do
    file="release-artifacts/${asset//@VER@/$VERSION}"
    if [ ! -f "$file" ]; then
        echo "::error::Expected release asset missing: $file"
        missing=1
    fi
    files+=("$file")
done
if [ "$missing" = 1 ]; then exit 1; fi
if [ "${DRY_RUN:-false}" = true ]; then exit 0; fi

if ! is_draft=$(gh release view "$TAG" --repo "$GITHUB_REPOSITORY" --json isDraft --jq .isDraft); then
    echo "::error::Cannot find the release for $TAG"
    exit 1
fi
if [ "$is_draft" != true ]; then
    echo "::error::The release for $TAG must still be a draft"
    exit 1
fi

gh release upload "$TAG" --repo "$GITHUB_REPOSITORY" --clobber "${files[@]}"
