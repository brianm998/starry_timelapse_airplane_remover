#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS signed release (macos-26)" of cli.yml: the Developer ID signed, notarized cli and gui
# packages, cli/.build/star_cli_<version>.pkg and gui/.build/star_app_<version>.pkg.
#
#   macos-signed-release.sh               the whole job on this Mac (docs/release-local.md)
#   macos-signed-release.sh --dry-run     the same, ad-hoc signed and not notarized
#   macos-signed-release.sh keychain|notary-key|cli|gui|cleanup     the workflow's steps
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

keychain() {
    rl_require_env APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_TEAM_ID
    local kc="$RL_TMP/build.keychain"
    rl_keychain_create "$kc" "$APPLE_CERTIFICATE_P12_BASE64" "$APPLE_CERTIFICATE_PASSWORD" "${KEYCHAIN_PASSWORD:-}" \
        /usr/bin/codesign /usr/bin/pkgbuild /usr/bin/productsign /usr/bin/security
    # Both identities, fail fast otherwise. NOT `-p codesigning`: the Installer certificate is not
    # under that policy, so the filter would hide it.
    "$RL_SECURITY" find-identity -v "$kc"
    local app inst
    app=$("$RL_SECURITY" find-identity -v "$kc" | grep -c "Developer ID Application:.*${APPLE_TEAM_ID}" || true)
    inst=$("$RL_SECURITY" find-identity -v "$kc" | grep -c "Developer ID Installer:.*${APPLE_TEAM_ID}" || true)
    if [ "$app" -lt 1 ] || [ "$inst" -lt 1 ]; then
        rl_die "Missing Developer ID identities for team ${APPLE_TEAM_ID}. Found: Application=${app}," \
            "Installer=${inst} (need 1 of each). Check that APPLE_CERTIFICATE_P12_BASE64 was exported from" \
            "'My Certificates' in Keychain Access with BOTH identities and their private keys."
    fi
}

cli() { (cd cli && bash release.sh); }
gui() { (cd gui && bash release.sh); }

cleanup() {
    rl_keychain_remove "$RL_TMP/build.keychain"
    rm -f "$RL_TMP/build.keychain.p12"
    rm -rf "$RL_TMP/private_keys"
}

all() {
    rl_require_release
    rl_fresh
    if [ "$RL_DRY" != true ]; then
        rl_require_env APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_TEAM_ID \
            APPLE_API_KEY_P8_BASE64 APPLE_API_KEY_ID APPLE_API_ISSUER_ID
    fi
    rl_need xcode git eigen cmake python3
    bash scripts/release/macos-deps.sh opencv-if-missing
    bash scripts/release/macos-deps.sh decision-trees-if-missing
    bash scripts/release/macos-deps.sh ffmpeg-ensure external_binaries/bin gpl
    bash scripts/release/macos-deps.sh ffmpeg-check external_binaries/bin
    bash scripts/release/macos-deps.sh videos
    export STAR_DERIVED_DATA="$RL_TMP/dd"
    if [ "$RL_DRY" = true ]; then
        export STAR_ADHOC_SIGNING=true STAR_SKIP_NOTARIZATION=true
    else
        export STAR_ADHOC_SIGNING=false STAR_SKIP_NOTARIZATION=false
        # the keychain only once the long builds are done
        keychain
        rl_api_key
        export SIGN_APP="Developer ID Application: Brian Martin (${APPLE_TEAM_ID})"
        export SIGN_PKG="Developer ID Installer: Brian Martin (${APPLE_TEAM_ID})"
        export APPLE_TEAM_ID APPLE_API_KEY_ID APPLE_API_ISSUER_ID
        export APPLE_API_KEY_PATH="$RL_TMP/private_keys/AuthKey_${APPLE_API_KEY_ID}.p8"
    fi
    cli
    gui
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
case "${1:-}" in
    '') all ;;
    keychain) keychain ;;
    notary-key) rl_api_key ;;
    cli) cli ;;
    gui) gui ;;
    cleanup) cleanup ;;
    *) rl_die "unknown phase $1" ;;
esac
