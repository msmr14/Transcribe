import Foundation
import os

private let setupLogger = Logger(subsystem: "com.local.TranscribeApp", category: "Setup")

@MainActor
final class ModelManager: ObservableObject {
    static let modelID = "mlx-community/parakeet-tdt-0.6b-v3"
    static let installCommand = "brew install ffmpeg pipx && pipx install mlx-audio"

    @Published private(set) var env: RuntimeEnvironmentStatus?
    @Published private(set) var isChecking = false
    @Published private(set) var isDownloading = false
    @Published private(set) var downloadStatusText: String = ""
    @Published var downloadError: String?

    private var downloadProcess: Process?
    private var downloadStderrBuf = Data()

    static var appVersionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    static var memoryGB: Int {
        Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
    }

    static var isAppleSilicon: Bool {
        var size = 0
        sysctlbyname("hw.optional.arm64", nil, &size, nil, 0)
        if size > 0 {
            var value: Int32 = 0
            sysctlbyname("hw.optional.arm64", &value, &size, nil, 0)
            return value == 1
        }
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    static var hardwareSummary: String {
        let arch = isAppleSilicon ? "Apple Silicon (arm64)" : "Intel (x86_64)"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return "\(arch) · \(memoryGB) GB RAM · macOS \(os)"
    }

    var canDownloadModel: Bool {
        guard let env else { return false }
        return env.pythonPath != nil && env.hasMlxAudio && !env.hasModelCache && !isDownloading
    }

    func refresh() {
        guard !isChecking else { return }
        isChecking = true
        Task.detached(priority: .utility) {
            let status = TranscriptionService.diagnoseEnvironment()
            await MainActor.run { [weak self] in
                self?.env = status
                self?.isChecking = false
            }
        }
    }

    func downloadModel(isRu: Bool) {
        guard !isDownloading else { return }
        guard let pythonPath = env?.pythonPath ?? {
            let path = TranscriptionService.resolveMlxAudioPythonPath()
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        }() else {
            downloadError = isRu
                ? "Python с mlx-audio не найден. Сначала установите зависимости командой: \(Self.installCommand)"
                : "Python with mlx-audio not found. Install dependencies first: \(Self.installCommand)"
            return
        }

        isDownloading = true
        downloadError = nil
        downloadStderrBuf.removeAll(keepingCapacity: false)
        downloadStatusText = isRu
            ? "Подключение к Hugging Face (около 2.5 ГБ)…"
            : "Connecting to Hugging Face (~2.5 GB)…"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        let script = """
        import sys
        from huggingface_hub import snapshot_download
        print("downloading_started", flush=True)
        path = snapshot_download("\(Self.modelID)")
        print(f"downloading_done:{path}", flush=True)
        """
        proc.arguments = ["-E", "-s", "-u", "-c", script]

        var processEnv = ProcessInfo.processInfo.environment
        for key in ["PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "HF_HUB_OFFLINE"] {
            processEnv.removeValue(forKey: key)
        }
        processEnv["HF_HUB_DISABLE_TELEMETRY"] = "1"
        processEnv["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        processEnv["PYTHONUNBUFFERED"] = "1"
        proc.environment = processEnv

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if text.contains("downloading_started") {
                        self.downloadStatusText = isRu
                            ? "Загрузка весов модели parakeet-tdt-0.6b-v3…"
                            : "Downloading parakeet-tdt-0.6b-v3 weights…"
                    } else if text.contains("downloading_done:") {
                        self.downloadStatusText = isRu ? "Загрузка завершена." : "Download complete."
                    }
                }
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.downloadStderrBuf.append(data)
                if self.downloadStderrBuf.count > 8192 {
                    self.downloadStderrBuf.removeSubrange(0..<(self.downloadStderrBuf.count - 8192))
                }
            }
        }

        proc.terminationHandler = { [weak self, weak proc] finished in
            let code = finished.terminationStatus
            let reason = finished.terminationReason
            Task { @MainActor [weak self, weak proc] in
                guard let self, let proc, self.downloadProcess === proc else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                self.downloadProcess = nil
                self.isDownloading = false
                if code == 0 {
                    setupLogger.notice("Model downloaded successfully")
                    self.downloadStatusText = ""
                    self.downloadError = nil
                    self.refresh()
                } else if reason == .uncaughtSignal {
                    self.downloadStatusText = ""
                } else {
                    let tail = String(data: self.downloadStderrBuf, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let msg = tail.isEmpty ? "exit code \(code)" : String(tail.suffix(400))
                    setupLogger.error("Model download failed: \(msg, privacy: .public)")
                    self.downloadStatusText = ""
                    self.downloadError = isRu
                        ? "Ошибка загрузки модели: \(msg)"
                        : "Model download failed: \(msg)"
                }
            }
        }

        do {
            try proc.run()
            self.downloadProcess = proc
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            isDownloading = false
            downloadStatusText = ""
            downloadError = error.localizedDescription
        }
    }

    func cancelDownload() {
        if let proc = downloadProcess, proc.isRunning {
            let pid = proc.processIdentifier
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
        downloadProcess = nil
        isDownloading = false
        downloadStatusText = ""
    }
}
