# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Shared by the scripts/release/macos-*.sh scripts, which hold the work of the macOS release jobs.
# Each runs in two places: a step of a GitHub workflow, which calls it with one or more phases, and
# the owner's Mac (MASON's release fallback, docs/release-local.md), which calls it with none.
# Sourced, never run. Written for bash 3.2.
#
# Outside GitHub (GITHUB_ACTIONS is not "true") rl_init also:
#   * keeps the signing secrets out of the environment of everything it starts;
#   * picks Xcode by DEVELOPER_DIR and a PATH with no package manager of another age on it;
#   * makes a temporary folder, and removes it, with any keychain, in every ending.
# It installs nothing, never uses sudo and never runs xcode-select.

# Every secret a release script can read: the names of the GitHub secrets.
RL_SECRET_NAMES="APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD KEYCHAIN_PASSWORD APPLE_TEAM_ID
APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID APPLE_API_ISSUER_ID APPSTORE_CERTIFICATE_P12_BASE64
APPSTORE_CERTIFICATE_PASSWORD APPSTORE_PROVISIONING_PROFILE_BASE64"

RL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RL_DRY=false
RL_TMP=""
RL_KEYCHAINS=""
RL_ARGS=()

rl_on_github() { [ "${GITHUB_ACTIONS:-}" = true ]; }

rl_die() {
    if rl_on_github; then echo "::error::$*"; else echo "error: $*" >&2; fi
    exit 1
}

# rl_init "$@": reads --dry-run (first argument only) and leaves the phases in RL_ARGS.
#
# A dry run signs, notarizes and uploads nothing. Only the argument selects it, never an environment
# variable, and it is refused where the release's secrets are set, so a release cannot fall into it.
rl_init() {
    if [ "${1:-}" = --dry-run ]; then
        rl_on_github && rl_die "--dry-run is for this Mac: a workflow says dry run with its dry_run input"
        RL_DRY=true
        shift
    fi
    # shellcheck disable=SC2034  # read by the scripts that source this
    RL_ARGS=(${@+"$@"})
    cd "$RL_ROOT" || exit 1

    if rl_on_github; then
        RL_TMP="${RUNNER_TEMP:?RUNNER_TEMP is not set}"
        return 0
    fi

    local name
    for name in $RL_SECRET_NAMES; do
        if [ "$RL_DRY" = true ] && [ -n "${!name:-}" ]; then
            rl_die "--dry-run refused: $name is set, so this looks like a release"
        fi
        # still readable here, no longer inherited by the builds
        export -n "${name?}"
    done

    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    # MacPorts, Fink and the user's shims stay off: their lipo, curl and swift behave differently.
    export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    # The GPU median merge crashes the owner's Mac (CLAUDE.md).
    export STAR_USE_GPU_FOR_MERGE=0
    if [ -n "${BUILD_NUMBER:-}" ]; then export STAR_BUILD_NUMBER="$BUILD_NUMBER"; fi

    umask 022
    RL_TMP="$(mktemp -d "${TMPDIR:-/tmp}/star-release.XXXXXX")" || rl_die "cannot make a temporary folder"
    chmod 700 "$RL_TMP"
    trap rl_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
}

rl_cleanup() {
    local kc
    for kc in $RL_KEYCHAINS; do rl_keychain_remove "$kc"; done
    [ -z "$RL_TMP" ] || rl_on_github || rm -rf "$RL_TMP"
}

# A release, not a dry run: the tree has to be the version MASON named, with its build number.
rl_require_release() {
    rl_on_github && return 0
    [ "$RL_DRY" = true ] && return 0
    local found
    [ -n "${VERSION:-}" ] || rl_die "VERSION is not set (MASON sets it; for a trial run pass --dry-run)"
    case "${BUILD_NUMBER:-}" in
        ''|0*|*[!0-9]*) rl_die "BUILD_NUMBER is not a positive integer (MASON sets it)" ;;
    esac
    found="$(cd StarCore && perl version.pl)"
    [ "$found" = "$VERSION" ] || rl_die "VERSION is $VERSION but this tree is $found"
}

# rl_require_env NAME...: all the missing ones, at once, by name only.
rl_require_env() {
    local name missing=""
    for name in "$@"; do
        [ -n "${!name:-}" ] || missing="$missing $name"
    done
    [ -z "$missing" ] || rl_die "not set:$missing (docs/release-local.md says where each comes from)"
}

# rl_need tool...: what this Mac lacks, all at once. Nothing is installed. A runner is not checked:
# the workflow installs what it needs. Names: xcode eigen jdk21, else a command.
rl_need() {
    rl_on_github && return 0
    local tool missing=""
    for tool in "$@"; do
        case "$tool" in
            xcode)
                [ -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ] ||
                    missing="$missing
  Xcode at DEVELOPER_DIR ($DEVELOPER_DIR)" ;;
            eigen)
                [ -f /opt/homebrew/include/eigen3/Eigen/Dense ] || [ -f /usr/local/include/eigen3/Eigen/Dense ] ||
                    missing="$missing
  Eigen headers (brew install eigen)" ;;
            jdk21)
                /usr/libexec/java_home -v 21 >/dev/null 2>&1 ||
                    missing="$missing
  a JDK 21 with jpackage (Temurin 21)" ;;
            pkg-config)
                command -v pkg-config >/dev/null 2>&1 || command -v pkgconf >/dev/null 2>&1 ||
                    missing="$missing
  pkg-config (brew install pkgconf)" ;;
            *)
                command -v "$tool" >/dev/null 2>&1 ||
                    missing="$missing
  $tool (brew install $tool)" ;;
        esac
    done
    [ -z "$missing" ] || rl_die "this Mac lacks:$missing"
    if command -v xcodebuild >/dev/null 2>&1; then xcodebuild -version | tr '\n' ' '; echo; fi
}

# Start a whole job the way the first try did. MASON kills a job when it restarts and runs it again
# after `git clean -fdx`, which leaves nested git repositories (OpenCV's and ffmpeg's sources, SwiftPM
# checkouts) half made; a build that trusted one would fail or be wrong.
rl_fresh() {
    rl_on_github && return 0
    local dir
    for dir in opencv/opencv ffmpeg/.work */.build; do
        [ ! -e "$RL_ROOT/$dir" ] || rm -rf "${RL_ROOT:?}/$dir"
    done
}

# Is $1 a Mach-O with both slices? (-verify_arch one at a time: some lipos have no -archs.)
rl_universal() {
    lipo "$1" -verify_arch arm64 >/dev/null 2>&1 && lipo "$1" -verify_arch x86_64 >/dev/null 2>&1
}

# rl_input <artifact> <path inside it>: the file of a needed job, from MASON's inputs, else nothing.
rl_input() {
    [ -n "${MASON_INPUTS:-}" ] && [ -e "$MASON_INPUTS/$1/$2" ] && echo "$MASON_INPUTS/$1/$2"
    return 0
}

# ── keychain ────────────────────────────────────────────────────────────────

RL_SECURITY="${STAR_RELEASE_SECURITY:-/usr/bin/security}"

rl_quote() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    printf '"%s"' "$s"
}

# security(1), with its arguments on stdin outside GitHub so that no password is in argv.
rl_security() {
    if rl_on_github; then
        "$RL_SECURITY" "$@"
        return
    fi
    local line="" arg
    for arg in "$@"; do line="$line $(rl_quote "$arg")"; done
    printf '%s\n' "${line# }" | "$RL_SECURITY" -i
}

# The user's search list, one path a line.
rl_keychain_list() {
    "$RL_SECURITY" list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'
}

# Take $1 out of the search list and delete it. Only our own entry goes: what another process
# added or removed meanwhile stays. Safe to run twice.
rl_keychain_remove() {
    local kc=$1 line ours found=false
    local keep=()
    ours="/$(basename "$(dirname "$kc")")/$(basename "$kc")"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in
            *"$ours"*) found=true ;;
            *) keep[${#keep[@]}]="$line" ;;
        esac
    done < <(rl_keychain_list)
    # never set an empty list: that would drop the user's own keychains
    if [ "$found" = true ] && [ "${#keep[@]}" -gt 0 ]; then
        "$RL_SECURITY" list-keychains -d user -s "${keep[@]}" || echo "warning: the keychain search list was not restored" >&2
    fi
    # security may store "x.keychain" as "x.keychain-db"
    "$RL_SECURITY" delete-keychain "$kc" >/dev/null 2>&1 || true
    rm -f "$kc" "$kc-db" "$kc.p12"
}

# rl_keychain_create <file> <p12 base64> <p12 password> <keychain password> <tool>...
# A temporary keychain holding the identities of the .p12, first in the search list.
rl_keychain_create() {
    local kc=$1 p12_b64=$2 p12_pass=$3 kc_pass=$4
    shift 4
    local p12="$kc.p12" tool line
    local trusted=() list=()
    for tool in "$@"; do trusted[${#trusted[@]}]=-T; trusted[${#trusted[@]}]="$tool"; done

    if ! rl_on_github; then
        kc_pass="$(openssl rand -hex 24)" || rl_die "cannot make a keychain password"
        RL_KEYCHAINS="$RL_KEYCHAINS $kc"
        # A kill skips the EXIT trap: a process in its own session waits for this one to be gone,
        # however it went, then removes the keychain and the temporary folder.
        STAR_RELEASE_SECURITY="$RL_SECURITY" perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or die' \
            /bin/bash "$RL_ROOT/scripts/release/keychain-watchdog.sh" $$ "$kc" "$RL_TMP" \
            </dev/null >/dev/null 2>&1 &
    fi

    (umask 077 && printf '%s\n' "$p12_b64" | base64 --decode > "$p12") || rl_die "the .p12 is not base64"
    rl_security create-keychain -p "$kc_pass" "$kc"
    # 6 h, well over a build
    rl_security set-keychain-settings -lut 21600 "$kc"
    rl_security unlock-keychain -p "$kc_pass" "$kc"
    rl_security import "$p12" -k "$kc" -P "$p12_pass" "${trusted[@]}"
    # needed for the tools above to use the private keys without a dialog
    rl_security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pass" "$kc" >/dev/null
    rm -f "$p12"
    while IFS= read -r line; do
        [ -z "$line" ] || list[${#list[@]}]="$line"
    done < <(rl_keychain_list)
    "$RL_SECURITY" list-keychains -d user -s "$kc" ${list[@]+"${list[@]}"}
}

# rl_api_key: APPLE_API_KEY_P8_BASE64 as the file notarytool and altool read.
rl_api_key() {
    rl_require_env APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID
    (umask 077 && mkdir -p "$RL_TMP/private_keys" &&
        printf '%s\n' "$APPLE_API_KEY_P8_BASE64" | base64 --decode > "$RL_TMP/private_keys/AuthKey_${APPLE_API_KEY_ID}.p8") ||
        rl_die "APPLE_API_KEY_P8_BASE64 is not base64"
}
