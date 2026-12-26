#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/Transcribe.app"
DIST_DIR="$ROOT_DIR/dist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"
DMG_NAME="Transcribe-${VERSION}-arm64.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
STAGE_DIR="$(mktemp -d)"

trap 'rm -rf "$STAGE_DIR"' EXIT

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "Error: $APP_BUNDLE not found. Run ./build.sh first." >&2
  exit 1
fi

mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH" "${DMG_PATH}.sha256"

cp -R "$APP_BUNDLE" "$STAGE_DIR/Transcribe.app"
ln -s /Applications "$STAGE_DIR/Applications"

diskutil image create from \
  --format UDZO \
  --volumeName "Transcribe ${VERSION}" \
  "$STAGE_DIR" \
  "$DMG_PATH" >/dev/null

(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")

echo "Created $DMG_PATH"
echo "Checksum: $(cat "${DMG_PATH}.sha256")"
