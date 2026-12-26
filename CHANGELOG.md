# Changelog

## 2.1.1 — 2026-12-26

### Performance & Responsiveness
- **Eliminated History inspector open lag**:
  - Replaced `TranscriptionHistoryItem` diffing in `HistoryView` with lightweight `Equatable` `HistoryRowSummary` + `HistoryRowView` (no 20 KB transcript string diffs per row).
  - Replaced 125 live SwiftUI relative-date formatter timers with a single shared `RelativeDateTimeFormatter` cached on open.
  - Moved History search filtering off `@MainActor` (100 ms debounce + background `Task`).
  - Removed redundant `.scrollEdgeEffectStyle(.soft)` stacking inside the inspector list and deferred `commitEdits` via `Task.yield()` so the inspector slide-in starts with zero hitch.
- **Eliminated SwiftUI invalidation storms**:
  - Removed unused `@ObservedObject` subscriptions on `history` and `vocabulary` from `ContentView`.
  - Split `AudioRecorder.meter` (`MicLevelModel`) and `NativeSpeechService.preview` (`LivePreviewModel`) into isolated leaf views so 80 ms mic ticks and streaming live text updates never invalidate `ContentView` or `TranscribeApp`.
  - Moved `VocabularyStore.learnAsync()` diffing off `@MainActor` and guarded `scheduleAutoSave()` against programmatic text loads.

## 2.1.0 — 2026-12-26

### Performance
- **2.08× faster Parakeet TDT (MLX) on 8 GB Macs**: tuned `chunk_duration` from `30s` to `60s` and `overlap_duration` from default `15s` to `5s` (measured on 101.5 s Russian audio: **21.09 s → 10.12 s**, `10.0×` realtime, identical character quality).
- **Zero extra disk I/O for TXT output**: `stt_worker.py` calls `model.generate(...)` directly in memory instead of writing/re-reading temp transcript files.
- **3-minute warm worker retention** (`IDLE_TIMEOUT_SECONDS = 180.0`): eliminates repeated 1.9 s cold reloads during active work while `MemoryPressure` still evicts immediately on low RAM.
- **Pre-compiled regexes** in `stt_worker.py` and cached `NSRegularExpression` in `VocabularyStore` (`ReplacementRegexCache`, `wordRegex`).
- **Throttled live preview updates** in `NativeSpeechService` (~10 Hz) so 50× realtime `SpeechAnalyzer` runs never saturate `@MainActor`.
- **120 ms debounced search** in `HistoryView` for instant typing across 200 long transcripts.

## 2.0.0 — 2026-12-26

### Added
- **Native macOS 27 `SpeechAnalyzer` engine** (`NativeSpeechService`): built-in offline Russian (`DictationTranscriber` with automatic punctuation) and English (`SpeechTranscriber`) transcription with zero Python, `ffmpeg`, or manual model download required. Supports `TXT` and `SRT` with real `CMTimeRange` timestamps and live streaming preview.
- **Smart first-run engine default**: automatically selects `Apple SpeechAnalyzer` when no local Parakeet cache is present, so fresh installs work immediately out of the box.
- **On-device Apple Intelligence provider** (`FoundationModels` / `SystemLanguageModel`): optional text polishing 100% on-device with no API key, Keychain, or network.
- **macOS 27 UI polish**: `windowBackgroundDragBehavior(.enabled)`, `@Environment(\.appearsActive)`, `TabContent.help(...)`, live microphone level metering.
- **In-app setup & model downloader** (`ModelManager`): detects Python/`mlx-audio`, `ffmpeg`, and `parakeet-tdt-0.6b-v3` cache, downloads the model inside the app, and exports privacy-safe diagnostics.
- **Opt-in GitHub Releases update checker** (`UpdateChecker`) in Settings with zero automatic phone-home.
- **Free release automation**: `.github/workflows/release.yml` automatically tests, builds, packages `Transcribe-<version>-arm64.dmg` + `.sha256`, and publishes GitHub Releases on `v*` tags using modern `diskutil image create from`.
- **Restore Original** button after AI polishing, multi-select delete in History, and precomputed preview caching.
- **Automated test suites** (`tests/test_stt_worker.py` + `tests/CoreLogicTests.swift`), `SECURITY.md`, `Credits.html`, `PrivacyInfo.xcprivacy`, `en.lproj`/`ru.lproj` strings, and `Transcribe.entitlements`.

### Fixed
- Eliminated all passive Keychain reads on launch, provider switches, and Settings close; removed `.v2/.v3` Keychain pollution and fake deletion success.
- Fixed `SIGPIPE` crash, stdout JSON framing races, `CheckedContinuation` leaks, swallowed `stderr`, idle-timeout dispatch races, unbuffered stdin reads, `ffmpeg` timeout scaling, and `SIGTERM` child cleanup.
- Fixed queue cancellation races, cross-file overwrites during AI polish, SRT batch cue renumbering, `fileImporter` UTIs, corrupted JSON silent wipes, and `VocabularyStore` main-thread blocking/dictionary poisoning.
- Replaced byte-by-byte main-thread HTTP reads with off-main-actor chunked/SSE streaming, scaled Anthropic `max_tokens`, fixed `AIRedirectGuard` port/case checks, wrapped transcripts in `<transcript>` delimiters, and unlocked Kilo model/effort editing.
- Removed private `MultitouchSupport.framework` (`dlopen`), conflicting `⌘+T+R` global monitor, and dead `AppIconDark.icns`.
- Required confirmation for `transcribe://open?path=...`, restored native `Help`/`View`/`Toolbar` menus, and fixed `findMainWindow()`.
