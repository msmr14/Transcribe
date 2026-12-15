#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="$ROOT_DIR/Transcribe.app"
SDK_PATH="$(xcrun --show-sdk-path)"

echo "Building Transcribe.app against SDK: $SDK_PATH"

rm -rf "$APP_BUNDLE/Contents/Resources/__pycache__"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

swiftc -O -whole-module-optimization -cross-module-optimization \
  -Xlinker -dead_strip \
  -sdk "$SDK_PATH" \
  -target arm64-apple-macosx27.2 \
  -parse-as-library \
  "$ROOT_DIR"/Sources/TranscribeApp/*.swift \
  -o "$APP_BUNDLE/Contents/MacOS/TranscribeApp"

strip -x "$APP_BUNDLE/Contents/MacOS/TranscribeApp"

cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/stt_worker.py" "$APP_BUNDLE/Contents/Resources/stt_worker.py"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/Resources/AppIconDark.icns" "$APP_BUNDLE/Contents/Resources/AppIconDark.icns"
chmod +x "$APP_BUNDLE/Contents/Resources/stt_worker.py"

codesign --force --deep --sign - "$APP_BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/Transcribe.app
  cp -R "$APP_BUNDLE" /Applications/Transcribe.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Transcribe.app
  /System/Library/CoreServices/pbs -update
  echo "Installed to /Applications/Transcribe.app"
else
  echo "Built $APP_BUNDLE (pass --install to copy to /Applications)"
fi
