#!/usr/bin/env zsh
set -euo pipefail

# Notarization helper for public distribution (requires Apple Developer Program).
# Usage:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   NOTARY_PROFILE="transcribe-notary" \
#   ./scripts/notarize.sh
#
# One-time setup for NOTARY_PROFILE:
#   xcrun notarytool store-credentials "transcribe-notary" \
#     --apple-id "you@example.com" --team-id "TEAMID" --password "<app-specific-password>"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY='Developer ID Application: ...'}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to your xcrun notarytool keychain profile name}"

export SIGN_IDENTITY
"$ROOT_DIR/build.sh"
"$ROOT_DIR/scripts/package_dmg.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"
DMG_PATH="$ROOT_DIR/dist/Transcribe-${VERSION}-arm64.dmg"

echo "Submitting $DMG_PATH for notarization..."
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
spctl --assess --type open --context context:primary-signature --verbose "$DMG_PATH"

echo "Notarized and verified: $DMG_PATH"
