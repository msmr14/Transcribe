import Foundation
import AVFoundation
import AppKit

@MainActor
final class MicLevelModel: ObservableObject {
    @Published var level: Float = 0
}

@MainActor
final class AudioRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published var isRecording = false
    @Published var recordingStartedAt: Date?
    @Published var isPermissionDenied = false
    let meter = MicLevelModel()

    private var recorder: AVAudioRecorder?
    private var currentURL: URL?
    private var isStarting = false
    private var meteringTask: Task<Void, Never>?
    var onRecordingError: ((String) -> Void)?

    func startRecording(isRu: Bool = true) async throws {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        let granted = await requestMicrophonePermission()
        guard granted else {
            isPermissionDenied = true
            let msg = isRu
                ? "Нет доступа к микрофону. Разрешите в Системных настройках → Конфиденциальность и безопасность → Микрофон."
                : "Microphone access denied. Enable it in System Settings → Privacy & Security → Microphone."
            throw NSError(
                domain: "TranscribeApp.AudioRecorder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: msg]
            )
        }
        isPermissionDenied = false

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscribeMic-\(UUID().uuidString).wav")

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]

        let rec: AVAudioRecorder
        do {
            rec = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        rec.delegate = self
        rec.isMeteringEnabled = true
        rec.prepareToRecord()
        guard rec.record() else {
            try? FileManager.default.removeItem(at: url)
            let msg = isRu
                ? "Не удалось начать запись с микрофона."
                : "Failed to start microphone recording."
            throw NSError(
                domain: "TranscribeApp.AudioRecorder",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: msg]
            )
        }

        self.recorder = rec
        self.currentURL = url
        self.recordingStartedAt = Date()
        self.isRecording = true
        startMetering()
    }

    private func startMetering() {
        meteringTask?.cancel()
        meteringTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let rec = self.recorder, self.isRecording else { break }
                rec.updateMeters()
                let db = rec.averagePower(forChannel: 0)
                // Normalize -55 dB ... -5 dB -> 0.0 ... 1.0
                let normalized = max(0, min(1, (db + 55) / 50))
                self.meter.level = normalized
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func stopMetering() {
        meteringTask?.cancel()
        meteringTask = nil
        meter.level = 0
    }

    func stopRecording() -> URL? {
        stopMetering()
        guard let rec = recorder else {
            isRecording = false
            recordingStartedAt = nil
            currentURL = nil
            return nil
        }
        rec.delegate = nil
        rec.stop()
        recorder = nil
        isRecording = false
        recordingStartedAt = nil
        let url = currentURL
        currentURL = nil
        if let url,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int,
           size <= 44 {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    func cancelRecording() {
        stopMetering()
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        recordingStartedAt = nil
        if let url = currentURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentURL = nil
    }

    static func openMicrophonePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let message = error?.localizedDescription ?? "Microphone recording encoding error"
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.cancelRecording()
            self.onRecordingError?(message)
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        guard !flag else { return }
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            self.cancelRecording()
            self.onRecordingError?("Recording interrupted unexpectedly.")
        }
    }
}
