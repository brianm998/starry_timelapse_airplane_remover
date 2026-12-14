#!/bin/bash
#
# Prints a digest of the inputs CI keys the StarDecisionTrees cache on
# (cli.yml: Package.swift, release.sh, makeList.pl, Sources/**/*.swift).
# release.sh stamps it into lib/release/<os>/CACHE_KEY; the release scripts
# rebuild a prebuilt library whose stamp differs.
set -euo pipefail
cd "$(dirname "$0")"
{
    for f in Package.swift release.sh makeList.pl; do
        printf '%s %s\n' "$f" "$(git hash-object --stdin < "$f" | tr -d '\r')"
    done
    find Sources -name '*.swift' | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$f" "$(git hash-object "$f")"
    done
} | git hash-object --stdin
