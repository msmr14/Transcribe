import Foundation
import AVFoundation

@MainActor
final class AudioRecorder: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var recordingStartedAt: Date?

    private var recorder: AVAudioRecorder?
    private var currentURL: URL?

    func startRecording() async throws {
        let granted = await requestMicrophonePermission()
        guard granted else {
            throw NSError(
                domain: "TranscribeApp.AudioRecorder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Нет доступа к микрофону. Разрешите в Системных настройках → Конфиденциальность → Микрофон."]
            )
        }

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

        let rec = try AVAudioRecorder(url: url, settings: settings)
        rec.prepareToRecord()
        guard rec.record() else {
            throw NSError(
                domain: "TranscribeApp.AudioRecorder",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Не удалось начать запись с микрофона."]
            )
        }

        self.recorder = rec
        self.currentURL = url
        self.recordingStartedAt = Date()
        self.isRecording = true
    }

    func stopRecording() -> URL? {
        recorder?.stop()
        recorder = nil
        isRecording = false
        recordingStartedAt = nil
        let url = currentURL
        currentURL = nil
        return url
    }

    func cancelRecording() {
        recorder?.stop()
        recorder = nil
        isRecording = false
        recordingStartedAt = nil
        if let url = currentURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentURL = nil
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
}
