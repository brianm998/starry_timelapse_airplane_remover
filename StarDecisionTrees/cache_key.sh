#!/bin/bash
#
# Prints a digest of the inputs CI keys the StarDecisionTrees cache on
# (cli.yml: Package.swift, release.sh, makeList.pl, Sources/**/*.swift).
# release.sh stamps it into lib/release/<os>/CACHE_KEY; the release scripts
# rebuild a prebuilt library whose stamp differs.
#
# On Linux and Windows the Swift version is part of the digest too: a .swiftmodule built by
# one compiler cannot be imported by another, and the toolchain is whatever the
# machine has (the CI cache keys name the version for the same reason).
set -euo pipefail
cd "$(dirname "$0")"
swift_version=
case "$(uname -s)" in
    Linux|MINGW*|MSYS*)
        swift_version=$(swift --version)
        swift_version=${swift_version%%$'\n'*}
        swift_version=${swift_version%$'\r'}
        ;;
esac
{
    [ -z "$swift_version" ] || printf 'swift %s\n' "$swift_version"
    for f in Package.swift release.sh makeList.pl; do
        printf '%s %s\n' "$f" "$(git hash-object --stdin < "$f" | tr -d '\r')"
    done
    find Sources -name '*.swift' | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$f" "$(git hash-object "$f")"
    done
} | git hash-object --stdin
