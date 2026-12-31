#!/bin/bash

set -eo pipefail

STAR_VERSION=`cd ../StarCore ; perl version.pl`
PKG_NAME=".build/star_cli_${STAR_VERSION}.pkg"

# ── signing / notarization identity ──────────────────────────────────────────
# Both locally and in CI we sign with Brian's Developer ID. The defaults match
# what's installed on his Mac; CI overrides them via env vars wired to GitHub
# Actions secrets. Notarization auth has two modes:
#   * App Store Connect API key — used in CI. Set APPLE_API_KEY_PATH (.p8 file),
#     APPLE_API_KEY_ID, APPLE_API_ISSUER_ID.
#   * Keychain profile — local default. Falls back to `--keychain-profile star`
#     when no API key path is set (matches the existing `notarytool
#     store-credentials --keychain-profile star` setup).
SIGN_APP="${SIGN_APP:-Developer ID Application: Brian Martin (G3L75S65V9)}"
SIGN_PKG="${SIGN_PKG:-Developer ID Installer: Brian Martin (G3L75S65V9)}"

rm -rf .build
mkdir .build

# The same package build CI tests (`swift build -c release`), once per architecture, each in its own
# scratch directory so one can't overwrite the other, then joined with lipo.
ARCHS="arm64 x86_64"
slices=()
for arch in $ARCHS; do
    echo "building $arch"
    build=(swift build -c release --arch "$arch" --scratch-path ".build/arch-$arch")
    time "${build[@]}"
    slices+=("$("${build[@]}" --show-bin-path)/star")
done

# xcrun: another lipo (MacPorts) may be first on PATH.
xcrun lipo -create "${slices[@]}" -output .build/star
xcrun strip .build/star

# Both slices must be there, and nothing may be linked from outside the OS: an @rpath Swift
# back-deployment library, say, is in no user's package.
for arch in $ARCHS; do
    xcrun lipo .build/star -verify_arch "$arch" || { echo "ERROR: .build/star has no $arch slice" >&2; exit 1; }
done
libraries=$(xcrun otool -arch all -L .build/star)
foreign=$(awk '/^\t/ && $1 !~ /^\/(usr\/lib|System)\// { print $1 }' <<<"$libraries")
if [ -n "$foreign" ]; then
    echo "ERROR: .build/star depends on libraries macOS does not have:" >&2
    echo "$foreign" >&2
    exit 1
fi

# Hardened runtime is required for notarization, as is --timestamp (Apple's notary service rejects
# ad-hoc-timestamped signatures).
if [ "${STAR_ADHOC_SIGNING:-}" = true ]; then
    echo "ad-hoc signing with hardened runtime"
    codesign --force --options runtime --sign - .build/star
    SIGN_PKG=""
else
    echo "signing binary with hardened runtime"
    codesign --force --options runtime --timestamp --sign "$SIGN_APP" .build/star
fi

echo "packaging it up"

# Package it up for distribution. A star without StarCore's localization tables prints message keys
# instead of text on every machine but the one that built it (SwiftPM's Bundle.module falls back to
# the build directory), so make_pkg.sh installs them in /usr/local/share/star, where
# StarResources.swift looks. They are taken from the source tree: SwiftPM's bundle is a copy of
# exactly this directory (Package.swift `.copy`s it).
./make_pkg.sh .build/star \
	      ../StarCore/Sources/StarCore/Resources \
	      "${STAR_VERSION}" \
	      "$PKG_NAME" \
	      "$SIGN_PKG"

if [ "${STAR_SKIP_NOTARIZATION:-}" = true ]; then
    echo "Packaged $PKG_NAME"
    exit 0
fi

echo "notarize it"

# notarize it with apple
if [ -n "$APPLE_API_KEY_PATH" ]; then
    # CI path: App Store Connect API key.
    xcrun notarytool submit "$PKG_NAME" \
        --key "$APPLE_API_KEY_PATH" \
        --key-id "$APPLE_API_KEY_ID" \
        --issuer "$APPLE_API_ISSUER_ID" \
        --wait
else
    # Local path: pre-configured keychain profile.
    xcrun notarytool submit "$PKG_NAME" --keychain-profile star --wait
fi

echo "staple it"

# staple it as notarized
xcrun stapler staple $PKG_NAME

echo "signed, notarized and stapled results packaged up in ${PKG_NAME}"
