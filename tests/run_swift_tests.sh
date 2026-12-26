#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SDK_PATH="$(xcrun --show-sdk-path)"
BIN="$(mktemp)"
trap 'rm -f "$BIN"' EXIT

swiftc -O \
  -sdk "$SDK_PATH" \
  -target arm64-apple-macosx27.2 \
  -parse-as-library \
  "$ROOT_DIR/Sources/TranscribeApp/L10n.swift" \
  "$ROOT_DIR/Sources/TranscribeApp/TranscriptionService.swift" \
  "$ROOT_DIR/Sources/TranscribeApp/NativeSpeechService.swift" \
  "$ROOT_DIR/Sources/TranscribeApp/ModelManager.swift" \
  "$ROOT_DIR/Sources/TranscribeApp/UpdateChecker.swift" \
  "$ROOT_DIR/Sources/TranscribeApp/HistoryStore.swift" \
  "$ROOT_DIR/Sources/TranscribeApp/AITextService.swift" \
  "$ROOT_DIR/tests/CoreLogicTests.swift" \
  -o "$BIN"

"$BIN"
