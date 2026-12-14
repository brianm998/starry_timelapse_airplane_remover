#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

export STAR_VERSION_PL_VERSION=1.0.0 GITHUB_OUTPUT="$scratch/outputs"
export GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/heads/develop
export IN_VERSION=1.0.1 IN_BUILD=5 IN_DRY=true
resolve() {
    bash .github/scripts/resolve-release.sh > "$scratch/log" 2>&1
}
reject() {
    if resolve; then
        echo "Expected resolve-release to reject the input" >&2
        exit 1
    fi
    grep -F -- "$1" "$scratch/log"
    test ! -s "$GITHUB_OUTPUT"
}

resolve
grep -Fx '::notice::dry run: building 1.0.1 from a tree at 1.0.0; the bump commit exists only for a real build' "$scratch/log"
diff -u - "$GITHUB_OUTPUT" <<'OUTPUT'
version=1.0.1
build=5
tag=release/1.0.1-5
dry_run=true
OUTPUT

: > "$GITHUB_OUTPUT"
IN_VERSION=1.0 IN_DRY=true reject 'version must be X.Y.Z'
IN_BUILD=0 reject 'build must be a positive integer'
IN_DRY=false reject 'dispatch a real release on the tag release/1.0.1-5'
IN_DRY=false GITHUB_REF=refs/tags/release/1.0.1-5 reject "tag version 1.0.1 differs from version.pl's 1.0.0"

export GITHUB_EVENT_NAME=push
GITHUB_REF_NAME=release/1.0.1-5 reject "tag version 1.0.1 differs from version.pl's 1.0.0"
GITHUB_REF_NAME=release/1.0.0 resolve
diff -u - "$GITHUB_OUTPUT" <<'OUTPUT'
version=1.0.0
build=
tag=release/1.0.0
dry_run=false
OUTPUT

echo "resolve-release checks passed"
