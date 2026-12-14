#!/usr/bin/env bash
set -euo pipefail

missing=0
for group in "$@"; do
    name_of_group=${group%%:*}
    read -r -a names <<< "${group#*:}"
    available=true
    for name in "${names[@]}"; do
        if [ -z "${!name:-}" ]; then
            level=error
            if [ "$DRY_RUN" = true ]; then level=warning; fi
            echo "::$level::Missing release secret: $name"
            available=false
            missing=1
        fi
    done
    echo "$name_of_group=$available" >> "$GITHUB_OUTPUT"
done

if [ "$DRY_RUN" != true ]; then exit "$missing"; fi
