import Foundation

enum TranscriptionFormat: String, CaseIterable, Identifiable, Codable {
    case txt
    case srt

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
}

enum TranscriptionLanguage: String, CaseIterable, Identifiable, Codable {
    case auto
    case ru
    case en

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .auto: return "Auto"
        case .ru: return "RU"
        case .en: return "EN"
        }
    }

    var menuName: String {
        switch self {
        case .auto: return "Автоопределение"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

enum TranscriptionError: LocalizedError {
    case binaryNotFound(String)
    case cancelled
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "Не найден компонент: \(path)"
        case .cancelled:
            return "Транскрибация отменена"
        case .processFailed(let details):
            return details
        }
    }
}

private struct WorkerResponse: Decodable {
    let event: String
    let text: String?
    let error: String?
}

@MainActor
final class TranscriptionService: ObservableObject {
    @Published var isTranscribing = false
    @Published var statusLine: String = ""

    private static func resolveMlxAudioPythonPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Application Support/pipx/venvs/mlx-audio/bin/python",
            "\(home)/.local/pipx/venvs/mlx-audio/bin/python",
            "/opt/homebrew/bin/python3"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? candidates[0]
    }

    private let mlxAudioPythonPath = TranscriptionService.resolveMlxAudioPythonPath()
    private let fallbackWorkerPath = Bundle.main.bundlePath + "/Contents/Resources/stt_worker.py"

    private var workerProcess: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stdoutBuffer = Data()
    private var isWorkerReady = false
    private var readyContinuations: [CheckedContinuation<Void, Error>] = []
    private var pendingContinuation: CheckedContinuation<String, Error>?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    init() {
        // Lazy startup: do not occupy ~2.5 GB RAM until a file is actually dropped
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTranscribing else { return }
                self.shutdown()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }

    deinit {
        if let proc = workerProcess, proc.isRunning {
            proc.terminate()
        }
    }

    func shutdown() {
        let proc = workerProcess
        workerProcess = nil
        isWorkerReady = false
        stdoutBuffer.removeAll(keepingCapacity: false)
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe?.fileHandleForWriting.close()
        stdinPipe = nil
        stdoutPipe = nil
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func resolveWorkerScriptPath() -> String {
        if let bundled = Bundle.main.path(forResource: "stt_worker", ofType: "py") {
            return bundled
        }
        return fallbackWorkerPath
    }

    private func startWorkerIfNeeded() {
        if let proc = workerProcess, proc.isRunning { return }

        guard FileManager.default.isExecutableFile(atPath: mlxAudioPythonPath) else { return }
        let scriptPath = resolveWorkerScriptPath()
        guard FileManager.default.fileExists(atPath: scriptPath) else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: mlxAudioPythonPath)
        proc.arguments = ["-O", "-s", "-u", scriptPath]

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin"
        let currentPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(extraPaths):\(currentPath)"
        env["HF_HUB_OFFLINE"] = "1"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        // Drain stderr so the pipe buffer never blocks
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
        }

        outPipe.fileHandleForReading.readabilityHandler = { [weak self, weak proc] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor [weak self, weak proc] in
                guard let self, let proc, self.workerProcess === proc else { return }
                self.handleStdoutChunk(data)
            }
        }

        proc.terminationHandler = { [weak self, weak proc] _ in
            Task { @MainActor [weak self, weak proc] in
                guard let self, let proc, self.workerProcess === proc else { return }
                self.isWorkerReady = false
                self.workerProcess = nil
                self.stdinPipe = nil
                self.stdoutPipe = nil
                self.stdoutBuffer.removeAll(keepingCapacity: false)
                if let cont = self.pendingContinuation {
                    self.pendingContinuation = nil
                    cont.resume(throwing: TranscriptionError.processFailed("Воркер неожиданно завершился"))
                }
                let waiters = self.readyContinuations
                self.readyContinuations.removeAll()
                for cont in waiters {
                    cont.resume(throwing: TranscriptionError.processFailed("Воркер неожиданно завершился"))
                }
            }
        }

        do {
            stdoutBuffer.removeAll(keepingCapacity: false)
            try proc.run()
            self.workerProcess = proc
            self.stdinPipe = inPipe
            self.stdoutPipe = outPipe
            self.isWorkerReady = false
        } catch {
            self.workerProcess = nil
            self.stdinPipe = nil
            self.stdoutPipe = nil
        }
    }

    private func handleStdoutChunk(_ data: Data) {
        stdoutBuffer.append(data)
        while let newlineIndex = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer.subdata(in: 0..<newlineIndex)
            stdoutBuffer.removeSubrange(0...newlineIndex)
            guard !lineData.isEmpty,
                  let resp = try? JSONDecoder().decode(WorkerResponse.self, from: lineData) else {
                continue
            }
            switch resp.event {
            case "loading":
                statusLine = "loading"
            case "ready":
                isWorkerReady = true
                if isTranscribing {
                    statusLine = "transcribing"
                }
                let waiters = readyContinuations
                readyContinuations.removeAll()
                for cont in waiters {
                    cont.resume()
                }
            case "done":
                if let cont = pendingContinuation {
                    pendingContinuation = nil
                    cont.resume(returning: resp.text ?? "")
                }
            case "error":
                let msg = resp.error ?? "Неизвестная ошибка"
                if let cont = pendingContinuation {
                    pendingContinuation = nil
                    cont.resume(throwing: TranscriptionError.processFailed(msg))
                }
                for cont in readyContinuations {
                    cont.resume(throwing: TranscriptionError.processFailed(msg))
                }
                readyContinuations.removeAll()
            default:
                break
            }
        }
    }

    private func ensureWorkerReady() async throws {
        startWorkerIfNeeded()
        guard workerProcess != nil else {
            throw TranscriptionError.binaryNotFound(mlxAudioPythonPath)
        }
        if isWorkerReady { return }
        statusLine = "warming"
        try await withCheckedThrowingContinuation { continuation in
            readyContinuations.append(continuation)
        }
    }

    func cancel() {
        shutdown()
        if let cont = pendingContinuation {
            pendingContinuation = nil
            cont.resume(throwing: TranscriptionError.cancelled)
        }
        let waiters = readyContinuations
        readyContinuations.removeAll()
        for cont in waiters {
            cont.resume(throwing: TranscriptionError.cancelled)
        }
    }

    func transcribe(
        fileURL: URL,
        format: TranscriptionFormat = .txt,
        language: TranscriptionLanguage = .auto
    ) async throws -> String {
        isTranscribing = true
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Local speech transcription on Apple Silicon GPU"
        )
        defer {
            ProcessInfo.processInfo.endActivity(activity)
            isTranscribing = false
        }

        try await ensureWorkerReady()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscribeApp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let outputPrefix = tempDir.appendingPathComponent("transcript").path
        let payload: [String: Any] = [
            "audio": fileURL.path,
            "output_path": outputPrefix,
            "format": format.rawValue,
            "language": language.rawValue
        ]

        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        var lineData = jsonData
        lineData.append(0x0A)

        statusLine = "transcribing"

        do {
            try writeToWorker(lineData)
        } catch {
            // Worker may have exited due to idle timeout right before write; restart once
            shutdown()
            try await ensureWorkerReady()
            statusLine = "transcribing"
            try writeToWorker(lineData)
        }

        return try await withCheckedThrowingContinuation { continuation in
            self.pendingContinuation = continuation
        }
    }

    private func writeToWorker(_ data: Data) throws {
        guard let handle = stdinPipe?.fileHandleForWriting else {
            throw TranscriptionError.processFailed("Канал связи с воркером закрыт")
        }
        try handle.write(contentsOf: data)
    }
}
