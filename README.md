# Transcribe

Minimalist native macOS 27.2+ (Liquid Glass) speech-to-text app. Runs **100% locally offline** with two built-in engines:

- **Apple SpeechAnalyzer (zero setup)** — built-in macOS 27 on-device Russian (`DictationTranscriber` with punctuation) and English (`SpeechTranscriber`). Works immediately out of the box with no Python, `ffmpeg`, or manual downloads.
- **Parakeet TDT 0.6B v3 (MLX, optional)** — high-accuracy Apple Silicon GPU transcription via `mlx-audio` (`bfloat16`, 256 MB cache cap, 60 s idle auto-unload, friendly to 8 GB Unified Memory Macs).

## Install (Free Download)

1. Download `Transcribe-2.0.0-arm64.dmg` from [GitHub Releases](https://github.com/msmr14/Transcribe/releases/latest) and drag **Transcribe.app** to **Applications**.
2. Because this open-source build is ad-hoc signed (no paid Apple Developer ID), clear Gatekeeper quarantine once:
   ```zsh
   xattr -cr /Applications/Transcribe.app
   ```
3. Launch **Transcribe**. For Russian/English via **Apple SpeechAnalyzer**, you're ready immediately.
4. *(Optional)* To enable the **Parakeet TDT (MLX)** engine:
   ```zsh
   brew install ffmpeg pipx
   pipx install mlx-audio
   ```
   Then download the ~2.5 GB model directly from the in-app banner or **Settings → General**.

## Features

- **Native macOS 27 Liquid Glass UI** — `.buttonStyle(.glass)` / `.glassProminent`, `GlassEffectContainer`, unified toolbar, `.inspector` history sidebar, `.toolbarTitleMenu`, `.navigationDocument`, `.findNavigator` (`⌘F`), `windowBackgroundDragBehavior`, `appearsActive`, and native `Settings` (`⌘,`).
- **Dual Local ASR Engines** — switch between `Apple SpeechAnalyzer` (with live streaming preview) and `Parakeet TDT (MLX)` in `Settings` or the `Transcription` menu.
- **Batch Processing & Smart Filtering** — drop multiple audio/video files at once (including from Apple Voice Memos); unsupported files (such as `.waveform`) are skipped, and combined `SRT` files are renumbered cleanly.
- **Voice Recording with Live Metering** — record from the microphone (`⌘R`) with live input level bar, delegate error handling, and Privacy & Security settings link.
- **Persistent History** — searchable `.inspector` (`⌘Y`), multi-select delete, format badges, cached previews, and atomic `0600` JSON storage with corruption backup (`~/Library/Application Support/TranscribeApp/history.json`).
- **Optional AI Text Polishing (Off by Default)** — **Apple Intelligence** (on-device via `FoundationModels`, no key) or your own OpenAI-compatible / Anthropic API key in Keychain (zero Keychain reads on launch), SSE streaming, `<transcript>` prompt-injection delimiters, and **Restore Original**.
- **Self-Learning Vocabulary** — background `NSSpellChecker` + `NaturalLanguage` capitalization and conservative edit-distance learning (`~/Library/Application Support/TranscribeApp/vocabulary.json`).
- **Global Summon** — `⌥⇧T` (Carbon hotkey, no Accessibility permission needed).
- **Opt-In Update Checker** — manual `Check for Updates…` button in Settings (GitHub Releases API, zero launch telemetry).
- **Bilingual UI** — English and Russian (`System / RU / EN`).

## Requirements

- macOS 27.2+ on Apple Silicon (8 GB RAM recommended)
- Optional (for `Parakeet TDT MLX` engine only): Homebrew `ffmpeg`, `pipx`, `mlx-audio`

## Build From Source & Tests

```zsh
chmod +x build.sh scripts/*.sh tests/*.sh
./tests/run_swift_tests.sh
python3 -B -m unittest discover -s tests -p 'test_*.py' -v
./build.sh --install
./scripts/package_dmg.sh
```

Public notarized builds (optional, requires Apple Developer Program):

```zsh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="transcribe-notary" \
./scripts/notarize.sh
```

## Shortcuts

| Action | Shortcut |
|---|---|
| Summon window globally | `⌥⇧T` |
| Open file | `⌘O` |
| Record from microphone | `⌘R` |
| Paste file from clipboard | `⇧⌘V` |
| Find in transcript | `⌘F` |
| Copy transcription | `⇧⌘C` |
| Save result (`TXT` / `SRT`) | `⌘S` |
| Reveal source file in Finder | `⇧⌘R` |
| History inspector | `⌘Y` |
| Settings | `⌘,` |
| Text zoom | `⌘=` / `⌘-` / `⌘0` |
| Cancel (recording / AI polish / transcription) | `Esc` or `⌘.` |

## Security & Privacy

See [SECURITY.md](SECURITY.md) and [CHANGELOG.md](CHANGELOG.md).

## License

MIT
