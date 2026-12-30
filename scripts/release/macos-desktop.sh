#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# The job "macOS signed + notarized installer (macos-15)" of kotlin-client.yml: stard, the desktop app
# signed with Developer ID, its .dmg notarized, and the app image its end-to-end test runs.
#
#   macos-desktop.sh                 the whole job on this Mac (docs/release-local.md)
#   macos-desktop.sh --dry-run       the same, not signed with a certificate and not notarized
#   macos-desktop.sh stard|keychain|notary-key|dmg|notarize|verify|app-image|cleanup     the workflow's steps
#
# Makes star-desktop/build/compose/binaries/main/dmg/*.dmg and star-desktop-app.tar.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

stard() { (cd daemon && swift build -c release); }

keychain() {
    rl_require_env APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD APPLE_TEAM_ID
    local kc="$RL_TMP/build.keychain"
    rl_keychain_create "$kc" "$APPLE_CERTIFICATE_P12_BASE64" "$APPLE_CERTIFICATE_PASSWORD" "${KEYCHAIN_PASSWORD:-}" \
        /usr/bin/codesign /usr/bin/security
    "$RL_SECURITY" find-identity -v "$kc"
    "$RL_SECURITY" find-identity -v "$kc" | grep "Developer ID Application:.*${APPLE_TEAM_ID}" >/dev/null ||
        rl_die "Missing 'Developer ID Application' for team ${APPLE_TEAM_ID} in the imported .p12"
}

dmg() {
    (cd star-desktop &&
        ./gradlew packageDmg -Pffmpegdir="$PWD/../ffmpeg-bin" --no-daemon --stacktrace &&
        packaging/name-installers.sh build/compose/binaries/main/dmg)
}

the_dmg() {
    local dmgs=(build/compose/binaries/main/dmg/*.dmg)
    echo "${dmgs[0]}"
}

# KEY_PATH, KEY_ID, ISSUER
notarize() {
    cd star-desktop
    local DMG STATUS SUB STAPLED ATTEMPT
    DMG="$(the_dmg)"
    echo "Notarizing $DMG"
    xcrun notarytool submit "$DMG" --key "$KEY_PATH" --key-id "$KEY_ID" --issuer "$ISSUER" \
        --wait --output-format json | tee "$RL_TMP/notary.json"
    STATUS=$(python3 -c "import json;print(json.load(open('$RL_TMP/notary.json'))['status'])")
    SUB=$(python3 -c "import json;print(json.load(open('$RL_TMP/notary.json'))['id'])")
    if [ "$STATUS" != "Accepted" ]; then
        xcrun notarytool log "$SUB" --key "$KEY_PATH" --key-id "$KEY_ID" --issuer "$ISSUER" || true
        rl_die "notarization status=$STATUS"
    fi
    # Accepted, but stapler fetches the ticket from Apple's CloudKit endpoint, which drops the
    # connection now and then or has not got the ticket yet. Retry with a pause, as gui/release.sh does.
    STAPLED=0
    for ATTEMPT in 1 2 3 4 5 6 7 8; do
        echo "stapler staple attempt $ATTEMPT/8"
        if xcrun stapler staple "$DMG"; then STAPLED=1; break; fi
        if [ "$ATTEMPT" -lt 8 ]; then sleep 30; fi
    done
    [ "$STAPLED" = "1" ] || rl_die "stapler staple failed after 8 attempts"
    xcrun stapler validate "$DMG"
    echo "Notarized + stapled: $DMG"
    cd ..
}

verify() {
    cd star-desktop
    local DMG MNT
    DMG="$(the_dmg)"
    MNT=$(hdiutil attach "$DMG" -nobrowse -readonly | grep -o '/Volumes/.*' | head -1)
    codesign --verify --deep --strict --verbose=2 "$MNT/Star.app"
    spctl -a -vvv -t exec "$MNT/Star.app"   # must now be 'accepted' (source=Notarized Developer ID)
    hdiutil detach "$MNT"
    cd ..
}

app_image() {
    (cd star-desktop &&
        ./gradlew createDistributable -Pffmpegdir="$PWD/../ffmpeg-bin" --no-daemon --stacktrace &&
        tar -C build/compose/binaries/main/app -cf ../star-desktop-app.tar .)
}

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
    rl_need xcode git eigen cmake python3 jdk21
    bash scripts/release/macos-deps.sh opencv-if-missing
    bash scripts/release/macos-deps.sh decision-trees-if-missing
    bash scripts/release/macos-deps.sh ffmpeg-ensure ffmpeg-bin gpl
    bash scripts/release/macos-deps.sh ffmpeg-check ffmpeg-bin
    stard
    export JAVA_HOME GRADLE_USER_HOME="$RL_TMP/gradle"
    JAVA_HOME="$(/usr/libexec/java_home -v 21)"
    # a release build must have the macOS 26 icon
    export STAR_REQUIRE_MACOS_ICON=true
    unset STAR_SIGN_IDENTITY STAR_JPACKAGE_JDK
    if [ "$RL_DRY" != true ]; then
        keychain
        rl_api_key
        export STAR_SIGN_IDENTITY="Developer ID Application: Brian Martin (${APPLE_TEAM_ID})"
    fi
    dmg
    if [ "$RL_DRY" != true ]; then
        KEY_PATH="$RL_TMP/private_keys/AuthKey_${APPLE_API_KEY_ID}.p8"
        KEY_ID="$APPLE_API_KEY_ID"
        ISSUER="$APPLE_API_ISSUER_ID"
        notarize
        verify
    fi
    app_image
}

rl_init "$@"
set -- ${RL_ARGS[@]+"${RL_ARGS[@]}"}
case "${1:-}" in
    '') all ;;
    stard) stard ;;
    keychain) keychain ;;
    notary-key) rl_api_key ;;
    dmg) dmg ;;
    notarize) notarize ;;
    verify) verify ;;
    app-image) app_image ;;
    cleanup) cleanup ;;
    *) rl_die "unknown phase $1" ;;
esac
