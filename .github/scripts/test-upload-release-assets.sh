#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
    "release view")
        [ "$*" = "release view $TAG --repo $GITHUB_REPOSITORY --json isDraft --jq .isDraft" ]
        [ "$RELEASE_STATE" != missing ] || exit 1
        echo "$RELEASE_STATE"
        ;;
    "release upload")
        [ "$3 $4 $5 $6" = "$TAG --repo $GITHUB_REPOSITORY --clobber" ]
        shift 6
        printf '%s\n' "$@" > uploaded
        ;;
    *) echo "Unexpected gh call: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH"
export VERSION=1.2.3 TAG=release/1.2.3-1 GITHUB_REPOSITORY=test/star DRY_RUN=false
cd "$scratch"

for workflow in cli kotlin-client; do
    mkdir release-artifacts
    # Execute the workflow's actual upload command with its expected asset list.
    awk '
        /# EXPECTED-ASSETS-BEGIN/ { block = 1 }
        block { sub(/^          /, ""); print }
        block && /^bash / { exit }
    ' "$root/.github/workflows/$workflow.yml" > upload-step.sh
    ln -s "$root/.github" .github

    files=()
    while read -r asset; do
        files+=("release-artifacts/${asset//@VER@/$VERSION}")
    done < <(sed -n '/@VER@/s/^ *//p' upload-step.sh)
    if [ "$workflow" = cli ]; then count=5; else count=3; fi
    [ "${#files[@]}" = "$count" ]
    touch "${files[@]}" release-artifacts/unexpected.txt

    for state in false missing; do
        if RELEASE_STATE="$state" bash -e upload-step.sh; then
            echo "$workflow accepted release state $state" >&2
            exit 1
        fi
        test ! -e uploaded
    done

    DRY_RUN=true RELEASE_STATE=missing bash -e upload-step.sh
    test ! -e uploaded

    RELEASE_STATE=true bash -e upload-step.sh
    printf '%s\n' "${files[@]}" > expected
    diff -u expected uploaded
    rm uploaded "${files[0]}"

    if RELEASE_STATE=true bash -e upload-step.sh; then
        echo "$workflow accepted a missing asset" >&2
        exit 1
    fi
    test ! -e uploaded
    rm -r release-artifacts
    rm .github
    echo "$workflow upload checks passed"
done
