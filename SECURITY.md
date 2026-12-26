# Security & Privacy

## On-Device Default
- All speech-to-text transcription runs 100% locally on Apple Silicon GPU via `mlx-audio` (`mlx-community/parakeet-tdt-0.6b-v3`).
- `HF_HUB_OFFLINE=1` is enforced during transcription so the worker never contacts external servers.
- Microphone audio is written to a temporary WAV file and deleted immediately after transcription or cancellation.

## Optional AI Polishing
- Disabled by default.
- When explicitly enabled by the user, only recognized text (never audio or source media files) is sent over HTTPS to the configured provider (`HTTP` is restricted to `localhost` / `127.0.0.1` / `::1`).
- Transcripts are wrapped in `<transcript>...</transcript>` delimiters to mitigate prompt injection.
- Redirects across different schemes, hosts, or ports are blocked, preventing credential forwarding.
- API keys are stored solely in macOS Keychain and never written to preferences, history, logs, or diagnostic exports.
- The app never reads Keychain items at launch or when browsing Settings; keys are accessed only on explicit actions (`Test Connection`, `AI Polish`, or enabled `autoPolish`).

## External Links (`transcribe://`)
- Any file path received through the custom `transcribe://open?path=...` URL scheme requires explicit user confirmation before transcription begins. The confirmation alert notes when AI auto-polish is enabled.

## Local Storage
- `~/Library/Application Support/TranscribeApp/history.json` (max 200 items) and `vocabulary.json` are stored with POSIX mode `0600` (owner read/write only).
- Corrupted JSON files are backed up to `*.corrupt-<timestamp>.json` rather than silently overwritten.

## Reporting Vulnerabilities
Open an issue or contact the maintainer via https://github.com/msmr14/Transcribe.
