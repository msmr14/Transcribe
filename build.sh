#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="$ROOT_DIR/Transcribe.app"
SDK_PATH="$(xcrun --show-sdk-path)"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ENTITLEMENTS="$ROOT_DIR/Resources/Transcribe.entitlements"

echo "Building Transcribe.app against SDK: $SDK_PATH"

rm -rf "$APP_BUNDLE/Contents/Resources/__pycache__"
rm -rf "$APP_BUNDLE/Contents/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/ru.lproj"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

swiftc -O -whole-module-optimization \
  -Xlinker -dead_strip \
  -sdk "$SDK_PATH" \
  -target arm64-apple-macosx27.2 \
  -parse-as-library \
  "$ROOT_DIR"/Sources/TranscribeApp/*.swift \
  -o "$APP_BUNDLE/Contents/MacOS/TranscribeApp"

cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/stt_worker.py" "$APP_BUNDLE/Contents/Resources/stt_worker.py"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/Resources/PrivacyInfo.xcprivacy" "$APP_BUNDLE/Contents/Resources/PrivacyInfo.xcprivacy"
cp "$ROOT_DIR/Resources/Credits.html" "$APP_BUNDLE/Contents/Resources/Credits.html"
cp -R "$ROOT_DIR/Resources/en.lproj" "$APP_BUNDLE/Contents/Resources/en.lproj"
cp -R "$ROOT_DIR/Resources/ru.lproj" "$APP_BUNDLE/Contents/Resources/ru.lproj"
chmod +x "$APP_BUNDLE/Contents/Resources/stt_worker.py"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "Warning: ad-hoc signing (set SIGN_IDENTITY='Developer ID Application: ...' for stable Keychain & distribution)."
  codesign --force --sign - "$APP_BUNDLE"
else
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi

case "${1:-}" in
  --install)
    if pgrep -x TranscribeApp >/dev/null 2>&1; then
      echo "Stopping running TranscribeApp before install..."
      pkill -x TranscribeApp || true
      sleep 0.5
    fi
    rm -rf /Applications/Transcribe.app
    cp -R "$APP_BUNDLE" /Applications/Transcribe.app
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Transcribe.app
    /System/Library/CoreServices/pbs -update
    echo "Installed to /Applications/Transcribe.app"
    ;;
  --dmg)
    "$ROOT_DIR/scripts/package_dmg.sh"
    ;;
  --test)
    python3 -B -m unittest discover -s "$ROOT_DIR/tests" -p 'test_*.py' -v
    "$ROOT_DIR/tests/run_swift_tests.sh"
    ;;
  "")
    echo "Built $APP_BUNDLE (flags: --install | --dmg | --test)"
    ;;
  *)
    echo "Unknown flag: $1 (supported: --install | --dmg | --test)" >&2
    exit 1
    ;;
esac
