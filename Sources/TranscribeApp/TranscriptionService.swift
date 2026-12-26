import Foundation
import os

private let svcLogger = Logger(subsystem: "com.local.TranscribeApp", category: "Transcription")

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

    func menuName(isRu: Bool) -> String {
        switch self {
        case .auto: return isRu ? "Автоопределение" : "Auto-detect"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

enum WorkerStatus: Equatable {
    case idle
    case warming
    case loading
    case transcribing
}

struct RuntimeEnvironmentStatus: Equatable {
    let pythonPath: String?
    let hasMlxAudio: Bool
    let ffmpegPath: String?
    let hasModelCache: Bool

    var isReady: Bool {
        pythonPath != nil && hasMlxAudio && hasModelCache
    }
}

enum TranscriptionError: Error, Equatable {
    case binaryNotFound(String)
    case modelNotCached
    case busy
    case cancelled
    case timedOut
    case processFailed(String)

    func description(isRu: Bool) -> String {
        switch self {
        case .binaryNotFound(let path):
            return isRu
                ? "Не найден Python с mlx-audio (\(path)). Установите: pipx install mlx-audio"
                : "Python with mlx-audio not found (\(path)). Install with: pipx install mlx-audio"
        case .modelNotCached:
            return isRu
                ? "Модель mlx-community/parakeet-tdt-0.6b-v3 не загружена в локальный кэш Hugging Face."
                : "Model mlx-community/parakeet-tdt-0.6b-v3 is not downloaded to the local Hugging Face cache."
        case .busy:
            return isRu
                ? "Транскрибация уже выполняется."
                : "A transcription is already in progress."
        case .cancelled:
            return isRu ? "Транскрибация отменена." : "Transcription cancelled."
        case .timedOut:
            return isRu
                ? "Превышено время ожидания ответа от воркера."
                : "Timed out waiting for the transcription worker."
        case .processFailed(let details):
            return details
        }
    }
}

extension TranscriptionError: LocalizedError {
    var errorDescription: String? { description(isRu: true) }
}

private struct WorkerResponse: Decodable {
    let event: String
    let id: String?
    let text: String?
    let error: String?
    let warning: String?
}

/// Thread-safe accumulator for pipe stdout framing and stderr ring buffer.
private final class PipeBuffers: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutBuf = Data()
    private var stderrBuf = Data()
    private let maxStderrBytes = 16 * 1024

    func appendStdoutAndExtractLines(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        stdoutBuf.append(data)
        var lines: [Data] = []
        while let newlineIndex = stdoutBuf.firstIndex(of: 0x0A) {
            let lineData = stdoutBuf.subdata(in: 0..<newlineIndex)
            stdoutBuf.removeSubrange(0...newlineIndex)
            if !lineData.isEmpty {
                lines.append(lineData)
            }
        }
        return lines
    }

    func appendStderr(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        stderrBuf.append(data)
        if stderrBuf.count > maxStderrBytes {
            stderrBuf.removeSubrange(0..<(stderrBuf.count - maxStderrBytes))
        }
    }

    func stderrTail() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: stderrBuf, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        stdoutBuf.removeAll(keepingCapacity: false)
        stderrBuf.removeAll(keepingCapacity: false)
    }
}

@MainActor
final class TranscriptionService: ObservableObject {
    @Published var isTranscribing = false
    @Published var status: WorkerStatus = .idle
    @Published var lastWarning: String?

    private static let startupTimeoutSeconds: TimeInterval = 120
    private static let requestTimeoutSeconds: TimeInterval = 1800

    nonisolated static func resolveMlxAudioPythonPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Application Support/pipx/venvs/mlx-audio/bin/python",
            "\(home)/.local/pipx/venvs/mlx-audio/bin/python",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? candidates[0]
    }

    nonisolated static func resolveFFmpegPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    nonisolated static func hasCachedParakeetModel() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let hfHome = ProcessInfo.processInfo.environment["HF_HOME"] ?? "\(home)/.cache/huggingface"
        let hubDir = "\(hfHome)/hub/models--mlx-community--parakeet-tdt-0.6b-v3/snapshots"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: hubDir) else {
            return false
        }
        return entries.contains { !$0.hasPrefix(".") }
    }

    nonisolated static func diagnoseEnvironment() -> RuntimeEnvironmentStatus {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let pythonCandidates = [
            "\(home)/Library/Application Support/pipx/venvs/mlx-audio/bin/python",
            "\(home)/.local/pipx/venvs/mlx-audio/bin/python",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3"
        ]
        let python = pythonCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        let hasMlx = python.map { path in
            if path.contains("mlx-audio") { return true }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: path)
            proc.arguments = ["-c", "import mlx_audio"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus == 0
            } catch {
                return false
            }
        } ?? false
        let ffmpeg = resolveFFmpegPath()
        let cached = hasCachedParakeetModel()
        return RuntimeEnvironmentStatus(
            pythonPath: python,
            hasMlxAudio: hasMlx,
            ffmpegPath: ffmpeg,
            hasModelCache: cached
        )
    }

    private let mlxAudioPythonPath = TranscriptionService.resolveMlxAudioPythonPath()
    private let fallbackWorkerPath = Bundle.main.bundlePath + "/Contents/Resources/stt_worker.py"

    private let pipeBuffers = PipeBuffers()
    private var workerProcess: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var isWorkerReady = false
    private var readyContinuations: [CheckedContinuation<Void, Error>] = []
    private var pendingContinuation: CheckedContinuation<String, Error>?
    private var activeRequestID: String?
    private var workerExitedDuringIdle = false
    private var didReceiveResponseForRequest = false
    private var timeoutTask: Task<Void, Never>?
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    init() {
        signal(SIGPIPE, SIG_IGN)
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

    func diagnosticsText() -> String {
        let env = Self.diagnoseEnvironment()
        let tail = pipeBuffers.stderrTail()
        return """
        Transcribe \(ModelManager.appVersionString)
        Hardware: \(ModelManager.hardwareSummary)
        Python: \(env.pythonPath ?? "missing")
        mlx-audio: \(env.hasMlxAudio)
        ffmpeg: \(env.ffmpegPath ?? "missing")
        Model cached: \(env.hasModelCache)
        Worker running: \(workerProcess?.isRunning ?? false)
        Status: \(status)
        Stderr tail:
        \(tail.isEmpty ? "(empty)" : tail)
        """
    }

    func shutdown(failingWith error: Error = TranscriptionError.cancelled) {
        timeoutTask?.cancel()
        timeoutTask = nil

        let proc = workerProcess
        workerProcess = nil
        isWorkerReady = false
        workerExitedDuringIdle = false
        activeRequestID = nil
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe?.fileHandleForWriting.close()
        try? stdoutPipe?.fileHandleForReading.close()
        try? stderrPipe?.fileHandleForReading.close()
        stdinPipe = nil
        stdoutPipe = nil
        stderrPipe = nil
        pipeBuffers.clear()

        if let proc, proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }

        failAllWaiters(with: error)
    }

    private func failAllWaiters(with error: Error) {
        if let cont = pendingContinuation {
            pendingContinuation = nil
            activeRequestID = nil
            cont.resume(throwing: error)
        }
        let waiters = readyContinuations
        readyContinuations.removeAll()
        for cont in waiters {
            cont.resume(throwing: error)
        }
    }

    private func resolveWorkerScriptPath() -> String {
        if let bundled = Bundle.main.path(forResource: "stt_worker", ofType: "py") {
            return bundled
        }
        return fallbackWorkerPath
    }

    private func startWorkerIfNeeded() throws {
        if let proc = workerProcess, proc.isRunning { return }

        guard FileManager.default.isExecutableFile(atPath: mlxAudioPythonPath) else {
            throw TranscriptionError.binaryNotFound(mlxAudioPythonPath)
        }
        let scriptPath = resolveWorkerScriptPath()
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            throw TranscriptionError.binaryNotFound(scriptPath)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: mlxAudioPythonPath)
        proc.arguments = ["-E", "-s", "-u", scriptPath]

        var env = ProcessInfo.processInfo.environment
        // Strip untrusted Python/dynamic-linker variables before launching the venv
        for key in ["PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "DYLD_INSERT_LIBRARIES", "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH"] {
            env.removeValue(forKey: key)
        }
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

        let buffers = self.pipeBuffers
        buffers.clear()

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            buffers.appendStderr(data)
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                svcLogger.debug("\(text, privacy: .public)")
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { [weak self, weak proc] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            // Frame complete lines synchronously inside the pipe callback to guarantee FIFO ordering
            let lines = buffers.appendStdoutAndExtractLines(data)
            guard !lines.isEmpty else { return }
            let responses = lines.compactMap { line -> WorkerResponse? in
                if let decoded = try? JSONDecoder().decode(WorkerResponse.self, from: line) {
                    return decoded
                }
                let raw = String(data: line, encoding: .utf8) ?? "<binary>"
                svcLogger.error("Malformed worker JSON line: \(raw, privacy: .public)")
                return nil
            }
            guard !responses.isEmpty else { return }
            Task { @MainActor [weak self, weak proc] in
                guard let self, let proc, self.workerProcess === proc else { return }
                for resp in responses {
                    self.handleWorkerResponse(resp)
                }
            }
        }

        proc.terminationHandler = { [weak self, weak proc] terminated in
            let exitCode = terminated.terminationStatus
            Task { @MainActor [weak self, weak proc] in
                guard let self, let proc, self.workerProcess === proc else { return }
                let wasIdleBye = self.workerExitedDuringIdle
                let stderrTail = self.pipeBuffers.stderrTail()
                self.isWorkerReady = false
                self.workerProcess = nil
                self.workerExitedDuringIdle = false
                self.stdoutPipe?.fileHandleForReading.readabilityHandler = nil
                self.stderrPipe?.fileHandleForReading.readabilityHandler = nil
                self.stdinPipe = nil
                self.stdoutPipe = nil
                self.stderrPipe = nil

                let message: String
                if wasIdleBye && exitCode == 0 {
                    message = "__IDLE_EXIT__"
                } else if !stderrTail.isEmpty {
                    let snippet = String(stderrTail.suffix(400))
                    svcLogger.error("Worker exited (\(exitCode)): \(snippet, privacy: .public)")
                    message = "Worker exited (\(exitCode)): \(snippet)"
                } else {
                    svcLogger.error("Worker exited unexpectedly (\(exitCode))")
                    message = "Worker exited unexpectedly (\(exitCode))"
                }
                self.failAllWaiters(with: TranscriptionError.processFailed(message))
            }
        }

        do {
            try proc.run()
            self.workerProcess = proc
            self.stdinPipe = inPipe
            self.stdoutPipe = outPipe
            self.stderrPipe = errPipe
            self.isWorkerReady = false
            self.workerExitedDuringIdle = false
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            throw TranscriptionError.processFailed(error.localizedDescription)
        }
    }

    private func handleWorkerResponse(_ resp: WorkerResponse) {
        switch resp.event {
        case "loading":
            status = .loading
        case "ready":
            isWorkerReady = true
            if isTranscribing {
                status = .transcribing
            }
            let waiters = readyContinuations
            readyContinuations.removeAll()
            for cont in waiters {
                cont.resume()
            }
        case "bye":
            workerExitedDuringIdle = true
        case "warning":
            if let warning = resp.warning {
                lastWarning = warning
                svcLogger.warning("Worker warning: \(warning, privacy: .public)")
            }
        case "done":
            if let id = resp.id, let active = activeRequestID, id != active {
                return
            }
            didReceiveResponseForRequest = true
            timeoutTask?.cancel()
            timeoutTask = nil
            if let cont = pendingContinuation {
                pendingContinuation = nil
                activeRequestID = nil
                cont.resume(returning: resp.text ?? "")
            }
        case "error":
            if let id = resp.id, let active = activeRequestID, id != active {
                return
            }
            didReceiveResponseForRequest = true
            timeoutTask?.cancel()
            timeoutTask = nil
            let rawMsg = resp.error ?? "Unknown worker error"
            let error: TranscriptionError
            if rawMsg.hasPrefix("model_load_failed:") && (rawMsg.contains("LocalEntryNotFound") || rawMsg.contains("offline") || rawMsg.contains("Cannot find")) {
                error = .modelNotCached
            } else {
                error = .processFailed(rawMsg)
            }
            failAllWaiters(with: error)
        default:
            break
        }
    }

    private func ensureWorkerReady() async throws {
        try startWorkerIfNeeded()
        if isWorkerReady { return }
        status = .warming

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                readyContinuations.append(continuation)
                scheduleTimeout(seconds: Self.startupTimeoutSeconds)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel()
            }
        }
    }

    private func scheduleTimeout(seconds: TimeInterval) {
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.shutdown(failingWith: TranscriptionError.timedOut)
        }
    }

    func cancel() {
        shutdown(failingWith: TranscriptionError.cancelled)
    }

    func transcribe(
        fileURL: URL,
        format: TranscriptionFormat = .txt,
        language: TranscriptionLanguage = .auto
    ) async throws -> String {
        guard !isTranscribing, pendingContinuation == nil else {
            throw TranscriptionError.busy
        }
        isTranscribing = true
        lastWarning = nil
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Local speech transcription on Apple Silicon GPU"
        )
        defer {
            timeoutTask?.cancel()
            timeoutTask = nil
            ProcessInfo.processInfo.endActivity(activity)
            isTranscribing = false
            status = .idle
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscribeApp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let outputPrefix = tempDir.appendingPathComponent("transcript").path
        var attempt = 0
        while true {
            attempt += 1
            try Task.checkCancellation()
            try await ensureWorkerReady()

            let requestID = UUID().uuidString
            let payload: [String: Any] = [
                "id": requestID,
                "audio": fileURL.path,
                "output_path": outputPrefix,
                "format": format.rawValue,
                "language": language.rawValue
            ]
            var lineData = try JSONSerialization.data(withJSONObject: payload)
            lineData.append(0x0A)

            status = .transcribing
            didReceiveResponseForRequest = false

            do {
                try writeToWorker(lineData)
            } catch {
                if attempt == 1 {
                    shutdown(failingWith: TranscriptionError.cancelled)
                    continue
                }
                throw error
            }

            do {
                return try await sendAndAwaitResponse(requestID: requestID)
            } catch TranscriptionError.processFailed(let msg) where msg == "__IDLE_EXIT__" && attempt == 1 && !didReceiveResponseForRequest {
                svcLogger.notice("Worker exited on idle timeout during dispatch; retrying once")
                continue
            } catch TranscriptionError.processFailed(let msg) where msg == "__IDLE_EXIT__" {
                throw TranscriptionError.processFailed("Worker exited before completing request.")
            }
        }
    }

    private func sendAndAwaitResponse(requestID: String) async throws -> String {
        activeRequestID = requestID
        scheduleTimeout(seconds: Self.requestTimeoutSeconds)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.pendingContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeRequestID == requestID else { return }
                self.cancel()
            }
        }
    }

    private func writeToWorker(_ data: Data) throws {
        guard let handle = stdinPipe?.fileHandleForWriting else {
            throw TranscriptionError.processFailed("Worker pipe is closed.")
        }
        try handle.write(contentsOf: data)
    }
}
