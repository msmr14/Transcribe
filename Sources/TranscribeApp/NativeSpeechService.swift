import Foundation
import AVFoundation
import CoreMedia
import Speech
import os

private let nativeSpeechLogger = Logger(subsystem: "com.local.TranscribeApp", category: "NativeSpeech")

enum TranscriptionEngine: String, CaseIterable, Identifiable, Codable {
    case parakeetMLX = "parakeet"
    case appleSpeech = "apple_speech"

    var id: String { rawValue }

    func displayName(isRu: Bool) -> String {
        switch self {
        case .parakeetMLX:
            return isRu ? "Parakeet TDT (MLX, локально)" : "Parakeet TDT (MLX, local)"
        case .appleSpeech:
            return isRu ? "Apple SpeechAnalyzer (нативный)" : "Apple SpeechAnalyzer (native)"
        }
    }
}

enum NativeSpeechError: Error, LocalizedError {
    case unsupportedLocale(String)
    case assetNotReady(String)
    case unreadableAudio(String)
    case cancelled

    func description(isRu: Bool) -> String {
        switch self {
        case .unsupportedLocale(let code):
            return isRu
                ? "Apple SpeechAnalyzer не поддерживает язык «\(code)» на этом Mac."
                : "Apple SpeechAnalyzer does not support locale '\(code)' on this Mac."
        case .assetNotReady(let msg):
            return isRu
                ? "Системная модель речи Apple не готова: \(msg)"
                : "Apple on-device speech asset is not ready: \(msg)"
        case .unreadableAudio(let msg):
            return isRu
                ? "Не удалось открыть аудиофайл для SpeechAnalyzer: \(msg)"
                : "Could not open audio file for SpeechAnalyzer: \(msg)"
        case .cancelled:
            return isRu ? "Транскрибация отменена." : "Transcription cancelled."
        }
    }

    var errorDescription: String? {
        let savedUI = UserDefaults.standard.string(forKey: "uiLanguage") ?? UILanguage.system.rawValue
        return description(isRu: (UILanguage(rawValue: savedUI) ?? .system).isRussian)
    }
}

@MainActor
final class LivePreviewModel: ObservableObject {
    @Published var text: String = ""
}

@MainActor
final class NativeSpeechService: ObservableObject {
    let preview = LivePreviewModel()
    @Published var isTranscribing = false

    private var activeTask: Task<String, Error>?

    nonisolated static func installedLocaleIdentifiers() async -> [String] {
        let locales = await DictationTranscriber.installedLocales
        return locales.map(\.identifier).sorted()
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isTranscribing = false
        preview.text = ""
    }

    func transcribe(
        fileURL: URL,
        format: TranscriptionFormat,
        language: TranscriptionLanguage,
        isRu: Bool
    ) async throws -> String {
        cancel()
        isTranscribing = true
        preview.text = ""
        defer {
            isTranscribing = false
            activeTask = nil
        }

        let task = Task<String, Error> { [weak self] in
            try await Self.runAnalysis(
                fileURL: fileURL,
                format: format,
                language: language,
                isRu: isRu
            ) { [weak self] partial in
                Task { @MainActor [weak self] in
                    self?.preview.text = partial
                }
            }
        }
        activeTask = task

        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch is CancellationError {
            throw NativeSpeechError.cancelled
        }
    }

    nonisolated private static func resolveLocale(for language: TranscriptionLanguage) -> Locale {
        switch language {
        case .ru:
            return Locale(identifier: "ru_RU")
        case .en:
            return Locale(identifier: "en_US")
        case .auto:
            let preferred = Locale.preferredLanguages.first ?? "en_US"
            return preferred.hasPrefix("ru") ? Locale(identifier: "ru_RU") : Locale(identifier: "en_US")
        }
    }

    nonisolated private static func convertToPCMIfNeeded(_ url: URL) throws -> (url: URL, cleanup: Bool) {
        if let _ = try? AVAudioFile(forReading: url) {
            return (url, false)
        }
        // Container not natively readable by AVAudioFile (e.g., .mkv/.webm/.opus): convert via ffmpeg if available.
        guard let ffmpeg = TranscriptionService.resolveFFmpegPath() else {
            throw NativeSpeechError.unreadableAudio(url.lastPathComponent)
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscribeAppleSpeech-\(UUID().uuidString).wav")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = ["-y", "-v", "error", "-i", url.path, "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", tmp.path]
        proc.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, FileManager.default.fileExists(atPath: tmp.path) else {
            try? FileManager.default.removeItem(at: tmp)
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "ffmpeg error"
            throw NativeSpeechError.unreadableAudio(String(errText.prefix(200)))
        }
        return (tmp, true)
    }

    nonisolated private static func runAnalysis(
        fileURL: URL,
        format: TranscriptionFormat,
        language: TranscriptionLanguage,
        isRu: Bool,
        onPartial: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let targetLocale = resolveLocale(for: language)
        let isEnglish = targetLocale.language.languageCode?.identifier == "en"

        let (preparedURL, shouldCleanup) = try convertToPCMIfNeeded(fileURL)
        defer {
            if shouldCleanup {
                try? FileManager.default.removeItem(at: preparedURL)
            }
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: preparedURL)
        } catch {
            throw NativeSpeechError.unreadableAudio(error.localizedDescription)
        }

        // Use SpeechTranscriber for English (higher throughput), DictationTranscriber for Russian (supports ru_RU natively).
        if isEnglish,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: targetLocale) {
            let transcriber = SpeechTranscriber(
                locale: supported,
                preset: format == .srt ? .timeIndexedTranscriptionWithAlternatives : .transcription
            )
            try await ensureAssetsInstalled(for: [transcriber])
            let analyzer = SpeechAnalyzer(modules: [transcriber])

            let reader = Task<(String, [(CMTimeRange, String)]), Error> {
                var textParts: [String] = []
                var srtCues: [(CMTimeRange, String)] = []
                for try await result in transcriber.results {
                    try Task.checkCancellation()
                    guard result.isFinal else { continue }
                    let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !piece.isEmpty else { continue }
                    textParts.append(piece)
                    srtCues.append((result.range, piece))
                    onPartial(textParts.joined(separator: " "))
                }
                return (textParts.joined(separator: " "), srtCues)
            }

            defer { reader.cancel() }
            _ = try await analyzer.analyzeSequence(from: audioFile)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            let (fullText, cues) = try await reader.value
            return format == .srt ? formatSRT(cues) : fullText
        }

        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: targetLocale) else {
            throw NativeSpeechError.unsupportedLocale(targetLocale.identifier)
        }
        let transcriber = DictationTranscriber(
            locale: supported,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: format == .srt ? [.audioTimeRange] : []
        )
        try await ensureAssetsInstalled(for: [transcriber])
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let reader = Task<(String, [(CMTimeRange, String)]), Error> {
            var finalParts: [String] = []
            var srtCues: [(CMTimeRange, String)] = []
            var lastEmit = CFAbsoluteTimeGetCurrent()
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                if result.isFinal {
                    finalParts.append(piece)
                    srtCues.append((result.range, piece))
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmit >= 0.1 {
                        lastEmit = now
                        onPartial(finalParts.joined(separator: " "))
                    }
                } else {
                    // Throttle volatile UI updates to ~10 Hz so fast recognition never saturates @MainActor
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmit >= 0.1 {
                        lastEmit = now
                        onPartial((finalParts + [piece]).joined(separator: " "))
                    }
                }
            }
            return (finalParts.joined(separator: " "), srtCues)
        }

        defer { reader.cancel() }
        _ = try await analyzer.analyzeSequence(from: audioFile)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let (fullText, cues) = try await reader.value
        nativeSpeechLogger.notice("Native SpeechAnalyzer finished locale=\(supported.identifier, privacy: .public) chars=\(fullText.count)")
        return format == .srt ? formatSRT(cues) : fullText
    }

    nonisolated private static func ensureAssetsInstalled(for modules: [any SpeechModule]) async throws {
        let status = await AssetInventory.status(forModules: modules)
        switch status {
        case .installed:
            return
        case .supported, .downloading:
            if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                try await request.downloadAndInstall()
            }
        case .unsupported:
            throw NativeSpeechError.assetNotReady("unsupported")
        @unknown default:
            return
        }
    }

    nonisolated static func formatSRT(_ cues: [(range: CMTimeRange, text: String)]) -> String {
        var blocks: [String] = []
        var idx = 1
        for cue in cues {
            let trimmed = cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let start = max(0, cue.range.start.seconds.isFinite ? cue.range.start.seconds : 0)
            let dur = cue.range.duration.seconds.isFinite ? max(0.2, cue.range.duration.seconds) : 2.0
            let end = start + dur
            blocks.append("\(idx)\n\(srtTimestamp(start)) --> \(srtTimestamp(end))\n\(trimmed)")
            idx += 1
        }
        return blocks.joined(separator: "\n\n")
    }

    nonisolated private static func srtTimestamp(_ seconds: Double) -> String {
        let totalMs = max(0, Int((seconds * 1000.0).rounded()))
        let hours = totalMs / 3_600_000
        let mins = (totalMs % 3_600_000) / 60_000
        let secs = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, mins, secs, ms)
    }
}
