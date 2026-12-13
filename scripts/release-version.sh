#!/usr/bin/env bash
# Parse a MASON release tag.
#   scripts/release-version.sh <tag>            prints the version (X.Y.Z)
#   scripts/release-version.sh --build <tag>    prints the build number (empty for a legacy release/X.Y.Z tag)
# Accepted tags: release/X.Y.Z-N and release/X.Y.Z. The version must equal StarCore/version.pl's.
# Set STAR_VERSION_PL_VERSION to override the version.pl lookup (tests only).
set -euo pipefail
want=version
if [ "${1:-}" = "--build" ]; then want=build; shift; fi
if [ "$#" -ne 1 ]; then echo "usage: $0 [--build] release/X.Y.Z[-N]" >&2; exit 2; fi
tag="$1"
if [[ "$tag" =~ ^release/([0-9]+\.[0-9]+\.[0-9]+)(-([0-9]+))?$ ]]; then
    version="${BASH_REMATCH[1]}"
    build="${BASH_REMATCH[3]}"
else
    echo "ERROR: '$tag' is not release/X.Y.Z or release/X.Y.Z-N" >&2
    exit 1
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
current="${STAR_VERSION_PL_VERSION:-$(cd "$root/StarCore" && perl version.pl)}"
if [ "$version" != "$current" ]; then
    echo "ERROR: tag version $version differs from version.pl's $current" >&2
    exit 1
fi
if [ "$want" = build ]; then echo "$build"; else echo "$version"; fi
