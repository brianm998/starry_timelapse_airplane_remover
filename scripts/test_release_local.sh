#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# What scripts/release/lib.sh promises on the owner's Mac: a dry run cannot be a release, secrets stay
# out of argv and out of the builds, and the temporary keychain is gone in every ending, a kill too.
# `security` is a stub: no keychain is touched.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export TMPDIR="$T/tmp"
mkdir -p "$TMPDIR"
unset GITHUB_ACTIONS RUNNER_TEMP VERSION BUILD_NUMBER MASON_INPUTS
for name in $(bash -c '. "$1/scripts/release/lib.sh"; echo $RL_SECRET_NAMES' _ "$ROOT"); do unset "$name"; done

cat > "$T/security" <<'STUB'
#!/bin/bash
echo "argv: $*" >> "$STUB_DIR/argv"
run() {
    case "$1" in
        list-keychains)
            if [ "${4:-}" = -s ]; then shift 4; printf '%s\n' "$@" > "$STUB_DIR/list"
            else sed 's/.*/    "&"/' "$STUB_DIR/list"; fi ;;
        create-keychain) : > "$4-db"; printf '%s-db\n' "$4" >> "$STUB_DIR/list" ;;
        delete-keychain) rm -f "$2-db" ;;
    esac
}
if [ "${1:-}" = -i ]; then
    while IFS= read -r line; do eval "set -- $line"; echo "stdin: $1" >> "$STUB_DIR/stdin"; run "$@"; done
else
    run "$@"
fi
STUB
chmod +x "$T/security"
export STUB_DIR="$T" STAR_RELEASE_SECURITY="$T/security"

cat > "$T/job.sh" <<JOB
set -euo pipefail
. "$ROOT/scripts/release/lib.sh"
rl_init
echo "\$RL_TMP" > "$T/rl_tmp"
env > "$T/child-env"
rl_keychain_create "\$RL_TMP/build.keychain" "\$(echo p12 | base64)" "\$APPLE_CERTIFICATE_PASSWORD" unused /usr/bin/codesign
: > "$T/ready"
case "\$ENDING" in
    exit) exit 0 ;;
    fail) false ;;
    wait) sleep 60 & wait ;;
esac
rl_keychain_create "\$RL_TMP/build.keychain" "\$(echo p12 | base64)" "\$APPLE_CERTIFICATE_PASSWORD" unused /usr/bin/codesign
: > "$T/ready"
case "\$ENDING" in
    exit) exit 0 ;;
    fail) false ;;
    wait) sleep 60 & wait ;;
esac
JOB

# shellcheck disable=SC2329  # the helpers below are called through check
fail=0
check() { # <name> <command...>
    local name="$1"; shift
    if "$@"; then echo "ok: $name"; else echo "FAIL: $name"; fail=1; fi
}
# shellcheck disable=SC2329
refused() { ! "$@" >"$T/out" 2>&1; }
# shellcheck disable=SC2329
says() { grep -q -- "$1" "$T/out"; }

check "a dry run is refused where a release secret is set" \
    refused env APPLE_CERTIFICATE_PASSWORD=x bash "$ROOT/scripts/release/macos-desktop.sh" --dry-run
check "and says which" says APPLE_CERTIFICATE_PASSWORD
check "a dry run is refused on GitHub" \
    refused env GITHUB_ACTIONS=true RUNNER_TEMP="$T" bash "$ROOT/scripts/release/macos-testflight.sh" --dry-run
check "an environment variable does not make a dry run" \
    refused env RL_DRY=true DRY_RUN=true bash "$ROOT/scripts/release/macos-testflight.sh"
check "a release needs VERSION" says "VERSION is not set"
check "a release for another version than the tree is refused" \
    refused env VERSION=0.0.0 BUILD_NUMBER=1 bash "$ROOT/scripts/release/macos-signed-release.sh"
check "and says so" says "but this tree is"
version="$(cd "$ROOT/StarCore" && perl version.pl)"
check "a release names every missing secret" \
    refused env VERSION="$version" BUILD_NUMBER=1 bash "$ROOT/scripts/release/macos-testflight.sh"
check "the certificate among them" says APPSTORE_CERTIFICATE_P12_BASE64
check "the API key among them" says APPLE_API_ISSUER_ID

# shellcheck disable=SC2329
gone() { # <seconds>
    local i=0
    while [ "$i" -lt "$(($1 * 10))" ]; do
        if ! grep -q star-release "$T/list" && [ ! -e "$(cat "$T/rl_tmp")" ]; then return 0; fi
        sleep 0.1; i=$((i + 1))
    done
    return 1
}
secret='pass "word" \with spaces'
for ending in exit fail TERM KILL; do
    printf '/Users/x/login.keychain-db\n' > "$T/list"
    rm -f "$T/ready" "$T/argv" "$T/stdin" "$T/rl_tmp"
    how=$ending
    case "$ending" in TERM|KILL) how="wait" ;; esac
    ENDING=$how APPLE_CERTIFICATE_PASSWORD="$secret" \
        perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or die' /bin/bash "$T/job.sh" >"$T/out" 2>&1 &
    pid=$!
    if [ "$how" = wait ]; then
        i=0
        while [ ! -e "$T/ready" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
        check "$ending: the keychain is in the search list while the job runs" grep -q star-release "$T/list"
        # another process adds a keychain meanwhile
        echo /Users/x/other.keychain-db >> "$T/list"
        kill -"$ending" -- -"$pid"
    fi
    wait "$pid" 2>/dev/null || true
    check "$ending: keychain and folder are gone" gone 10
    check "$ending: the user's keychain stays" grep -qx /Users/x/login.keychain-db "$T/list"
    [ "$how" != wait ] || check "$ending: and the one added meanwhile" grep -qx /Users/x/other.keychain-db "$T/list"
    check "$ending: the password is not in argv" refused grep -F 'word' "$T/argv"
    check "$ending: the default keychain is never set" refused grep -q default-keychain "$T/argv" "$T/stdin"
    check "$ending: security read it from stdin" grep -q 'stdin: import' "$T/stdin"
    check "$ending: builds do not inherit it" refused grep -q APPLE_CERTIFICATE_PASSWORD "$T/child-env"
done

# a job MASON killed and started again must not find a half-made source checkout
tree="$T/tree"
mkdir -p "$tree/scripts/release" "$tree/opencv/opencv/.git" "$tree/ffmpeg/.work/src/x/.git" "$tree/cli/.build/checkouts/y/.git" "$tree/opencv/include"
cp "$ROOT/scripts/release/lib.sh" "$tree/scripts/release/"
# shellcheck disable=SC2016  # expanded by the inner bash
env -u RUNNER_TEMP bash -c '. "$1/scripts/release/lib.sh"; rl_fresh' _ "$tree"
check "a rerun starts without the half-made checkouts" refused ls -d "$tree/opencv/opencv" "$tree/ffmpeg/.work" "$tree/cli/.build"
check "and keeps the rest" test -d "$tree/opencv/include"

exit $fail
