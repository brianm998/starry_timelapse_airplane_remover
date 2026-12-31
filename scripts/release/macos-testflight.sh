#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS App Store build -> TestFlight (macos-26)" of cli.yml (gui/appstore_release.sh).
#
#   macos-testflight.sh               build, sign, export and UPLOAD to TestFlight. Never retried.
#   macos-testflight.sh --dry-run     archive only, ad-hoc signed: no certificate, no upload
#   macos-testflight.sh keychain|stage|gui|cleanup     the workflow's steps
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

keychain() {
    rl_require_env APPSTORE_CERTIFICATE_P12_BASE64 APPSTORE_CERTIFICATE_PASSWORD
    local kc="$RL_TMP/appstore.keychain"
    rl_keychain_create "$kc" "$APPSTORE_CERTIFICATE_P12_BASE64" "$APPSTORE_CERTIFICATE_PASSWORD" "${KEYCHAIN_PASSWORD:-}" \
        /usr/bin/codesign /usr/bin/productbuild /usr/bin/productsign /usr/bin/pkgbuild /usr/bin/security
    # No `-p codesigning`: the installer identity is not under that policy.
    "$RL_SECURITY" find-identity -v "$kc"
    local app_ids inst_ids teams
    app_ids=$("$RL_SECURITY" find-identity -v "$kc" | grep "Apple Distribution:" || true)
    inst_ids=$("$RL_SECURITY" find-identity -v "$kc" | grep -E "(Mac Installer Distribution|3rd Party Mac Developer Installer):" || true)
    if [ -z "$app_ids" ] || [ -z "$inst_ids" ]; then
        rl_die "Missing App Store identities in APPSTORE_CERTIFICATE_P12_BASE64. Found: Apple Distribution=$(echo -n "$app_ids" | grep -c . || true)," \
            "Mac Installer Distribution (or 3rd Party Mac Developer Installer)=$(echo -n "$inst_ids" | grep -c . || true) (need 1 of each, with private keys)."
    fi
    # "Apple Distribution: Name (TEAMID)" -> TEAMID; the profile, the API key and the app record must be this team's
    teams=$(echo "$app_ids" | sed -n 's/.*"Apple Distribution: .*(\([A-Z0-9]*\))".*/\1/p' | sort -u)
    if [ "$(echo "$teams" | wc -l)" -ne 1 ]; then
        rl_die "The .p12 has Apple Distribution identities for several teams: $(echo "$teams" | tr "\n" " ")"
    fi
    export APPSTORE_TEAM_ID="$teams"
    [ -z "${GITHUB_ENV:-}" ] || echo "APPSTORE_TEAM_ID=$teams" >> "$GITHUB_ENV"
}

stage() {
    if [ "$APPSTORE_CAN_EXPORT" = true ]; then
        printf '%s\n' "$APPSTORE_PROVISIONING_PROFILE_BASE64" | base64 --decode > "$RL_TMP/appstore.provisionprofile"
    fi
    if [ "$DRY_RUN" != true ]; then
        rl_api_key
    fi
}

gui() {
    cd gui
    if [ "$DRY_RUN" = true ]; then unset APPLE_API_KEY_PATH; fi
    if [ "$APPSTORE_CAN_EXPORT" != true ]; then
        bash appstore_release.sh --archive-only
    elif [ "$DRY_RUN" = true ]; then
        bash appstore_release.sh --export-only
    else
        bash appstore_release.sh
    fi
}

cleanup() {
    rl_keychain_remove "$RL_TMP/appstore.keychain"
    rm -f "$RL_TMP/appstore.keychain.p12" "$RL_TMP/appstore.provisionprofile"
    rm -rf "$RL_TMP/private_keys"
}

all() {
    rl_require_release
    rl_fresh
    if [ "$RL_DRY" != true ]; then
        rl_require_env APPSTORE_CERTIFICATE_P12_BASE64 APPSTORE_CERTIFICATE_PASSWORD \
            APPSTORE_PROVISIONING_PROFILE_BASE64 APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID APPLE_API_ISSUER_ID
    fi
    rl_need xcode git eigen cmake python3
    bash scripts/release/macos-deps.sh opencv-if-missing
    bash scripts/release/macos-deps.sh decision-trees-if-missing
    bash scripts/release/macos-deps.sh ffmpeg-ensure external_binaries/bin lgpl
    bash scripts/release/macos-deps.sh ffmpeg-check external_binaries/bin
    bash scripts/release/macos-deps.sh videos
    export STAR_DERIVED_DATA="$RL_TMP/dd"
    export APPSTORE_FFMPEG_DIR="$RL_ROOT/external_binaries/bin"
    if [ "$RL_DRY" = true ]; then
        export DRY_RUN=true APPSTORE_CAN_EXPORT=false APPSTORE_ADHOC_SIGNING=true
    else
        export DRY_RUN=false APPSTORE_CAN_EXPORT=true APPSTORE_ADHOC_SIGNING=false
        keychain
        stage
        export APPSTORE_PROFILE_PATH="$RL_TMP/appstore.provisionprofile"
        export APPSTORE_BUNDLE_ID="${APPSTORE_BUNDLE_ID:-}"
        export APPLE_API_KEY_ID APPLE_API_ISSUER_ID
        export APPLE_API_KEY_PATH="$RL_TMP/private_keys/AuthKey_${APPLE_API_KEY_ID}.p8"
    fi
    gui
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
case "${1:-}" in
    '') all ;;
    keychain) keychain ;;
    stage) stage ;;
    gui) gui ;;
    cleanup) cleanup ;;
    *) rl_die "unknown phase $1" ;;
esac
