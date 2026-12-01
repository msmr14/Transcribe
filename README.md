# Transcribe

Minimalist native macOS speech-to-text app powered by Apple Silicon GPU (`mlx-audio` + NVIDIA Parakeet TDT 0.6B v3). Runs 100% locally offline.

## Features

- **Native macOS 27 (Tahoe) UI** — lightweight SwiftUI + AppKit binary (~430 KB), lives quietly in the Menu Bar (`MenuBarExtra`) with adaptive Light/Dark Dock icon.
- **Fast Local ASR** — runs `mlx-community/parakeet-tdt-0.6b-v3` in `bfloat16` via a lazy-loaded persistent MLX worker with 256 MB GPU cache cap, 60-second idle auto-unload, and macOS `Memory Pressure` eviction (friendly to 8 GB Unified Memory Macs).
- **Audio Preprocessing** — automatic `ffmpeg` speech cleanup (`highpass`, `lowpass`, dynamic normalization, optional pause trimming for `TXT`) while preserving exact timestamps for `SRT`.
- **Voice Recording & Drop Anything** — drag-and-drop audio/video files (including directly from Apple Voice Memos), paste files from clipboard (`⇧⌘V`), Finder Services right-click action, URL scheme (`transcribe://open?path=...`), or record directly from the microphone (`⌘R`).
- **Global Summon** — bring the window to front from any app via `⌘+T+R` or `⌥⇧T`.
- **Hardware Trackpad Haptics** — restrained Force Touch Taptic Engine feedback on drop, recording, completion, copy, and save.
- **Self-Learning Vocabulary** — local spellcheck (`NSSpellChecker`), named-entity capitalization (`NaturalLanguage`), and automatic learning from user edits (`~/Library/Application Support/TranscribeApp/vocabulary.json`).
- **Bilingual Interface** — full English and Russian UI localization (`System / RU / EN`).

## Requirements

- macOS 15+ on Apple Silicon (built with macOS 26/27 SDK for native Liquid Glass styling)
- Xcode Command Line Tools (`xcode-select --install`)
- Homebrew `ffmpeg` and `pipx`
- `mlx-audio` (`pipx install mlx-audio`)

## Setup & Build

```zsh
# 1. Install runtime dependencies
brew install ffmpeg pipx
pipx install mlx-audio

# 2. Pre-download the local ASR model (~2.5 GB once, cached offline afterwards)
"$(dirname "$(readlink -f ~/.local/bin/mlx_audio.stt.generate)")/python" -c \
  "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/parakeet-tdt-0.6b-v3')"

# 3. Build and install /Applications/Transcribe.app
chmod +x build.sh
./build.sh --install
open /Applications/Transcribe.app
```

## Shortcuts

| Action | Shortcut |
|---|---|
| Summon window globally | `⌘+T+R` or `⌥⇧T` |
| Open file | `⌘O` |
| Record from microphone | `⌘R` |
| Paste file from clipboard | `⇧⌘V` |
| Copy transcription | `⇧⌘C` |
| Save result (`TXT` / `SRT`) | `⌘S` |
| Reveal source file in Finder | `⇧⌘R` |
| Text zoom | `⌘+` / `⌘-` / `⌘0` |
| Cancel transcription | `Esc` or `⌘.` |

## License

MIT
