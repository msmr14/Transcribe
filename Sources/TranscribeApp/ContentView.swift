import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct QueuedFile {
    let url: URL
    let displayName: String
    let cleanupAfter: Bool
}

struct BatchResultItem: Identifiable, Equatable {
    let id: UUID
    let fileName: String
    var text: String
    let format: TranscriptionFormat
    let historyID: UUID?
    let sourceURL: URL?
    var aiSummary: String?
}

struct TranscriptDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        var types: [UTType] = [.plainText]
        if let srt = UTType(filenameExtension: "srt") {
            types.append(srt)
        }
        return types
    }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let str = String(data: data, encoding: .utf8) {
            self.text = str
        } else {
            self.text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct DroppedMediaFile: Transferable {
    let url: URL
    let displayName: String
    let cleanupAfter: Bool

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { (url: URL) in
            DroppedMediaFile(url: url, displayName: url.lastPathComponent, cleanupAfter: false)
        }
        FileRepresentation(importedContentType: .audio) { received in
            try Self.importReceivedFile(received)
        }
        FileRepresentation(importedContentType: .movie) { received in
            try Self.importReceivedFile(received)
        }
    }

    private static func importReceivedFile(_ received: ReceivedTransferredFile) throws -> DroppedMediaFile {
        let name = received.file.lastPathComponent
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "_" + name)
        try FileManager.default.copyItem(at: received.file, to: dest)
        return DroppedMediaFile(url: dest, displayName: name, cleanupAfter: true)
    }
}

enum MediaFileFilter {
    static let allowedExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aiff", "aif", "aifc", "ogg", "oga", "opus",
        "flac", "aac", "wma", "caf", "amr", "alac", "mp2", "mka",
        "mp4", "mov", "mkv", "webm", "avi", "m4v", "ts", "mts", "m2ts",
        "mpg", "mpeg", "3gp", "3g2", "flv", "wmv", "ogv"
    ]

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.audio, .movie, .audiovisualContent, .mpeg4Audio, .mpeg4Movie, .mp3, .wav, .aiff]
        for ext in allowedExtensions.sorted() {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }

    static func isSupported(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return false
        }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if allowedExtensions.contains(ext) {
            return true
        }
        if let type = UTType(filenameExtension: ext) {
            return type.conforms(to: .audio) || type.conforms(to: .movie) || type.conforms(to: .audiovisualContent)
        }
        return false
    }
}

enum ViewState {
    case idle
    case processing(fileName: String, startedAt: Date)
    case result(fileName: String)
}

@MainActor
final class ContentViewModel: ObservableObject {
    @Published var state: ViewState = .idle
    @Published var engine: TranscriptionEngine {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "transcriptionEngine") }
    }
    @Published var language: TranscriptionLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "transcriptionLanguage") }
    }
    @Published var format: TranscriptionFormat {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: "transcriptionFormat") }
    }
    @Published var uiLanguage: UILanguage {
        didSet {
            UserDefaults.standard.set(uiLanguage.rawValue, forKey: "uiLanguage")
        }
    }
    @Published var fontSize: Double {
        didSet {
            UserDefaults.standard.set(fontSize, forKey: "resultFontSize")
        }
    }
    @Published var autoCopyEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCopyEnabled, forKey: "autoCopyEnabled")
        }
    }
    @Published var isHistoryPresented: Bool {
        didSet {
            UserDefaults.standard.set(isHistoryPresented, forKey: "isHistoryPresented")
        }
    }
    @Published var resultText: String = ""
    @Published var resultFormat: TranscriptionFormat = .txt
    @Published var currentFileURL: URL?
    @Published var currentHistoryID: UUID?
    @Published var batchResults: [BatchResultItem] = []
    @Published var selectedBatchItemID: UUID?
    @Published var isDropTargeted = false
    @Published var isFileImporterPresented = false
    @Published var isFileExporterPresented = false
    @Published var isFindPresented = false
    @Published var copied = false
    @Published var errorMessage: String?
    @Published var showOpenMicSettingsButton = false
    @Published var aiMessage: String?
    @Published var aiSummary: String?
    @Published var aiSummaryTitle: String = ""
    @Published var aiSummaryAutoShowGeneration = 0
    @Published var aiSummaryDismissGeneration = 0
    @Published var isAIPolishing = false
    @Published var prePolishText: String?
    @Published var pendingExternalURLs: [URL]?
    @Published var queueCurrent: Int = 0
    @Published var queueTotal: Int = 0

    private var originalResultText: String = ""
    private var resultGeneration = UUID()
    private var copiedResetTask: Task<Void, Never>?
    private var autoSaveTask: Task<Void, Never>?
    private var pendingQueue: [QueuedFile] = []
    private var isQueueRunning = false
    var activeQueueRunID: UUID?
    var activeQueueTask: Task<Void, Never>?
    var onOpenFiles: (([URL]) -> Void)?

    init() {
        let savedUI = UserDefaults.standard.string(forKey: "uiLanguage") ?? UILanguage.system.rawValue
        self.uiLanguage = UILanguage(rawValue: savedUI) ?? .system

        if let savedEngine = UserDefaults.standard.string(forKey: "transcriptionEngine"),
           let parsedEngine = TranscriptionEngine(rawValue: savedEngine) {
            self.engine = parsedEngine
        } else {
            // Zero-setup default: use built-in Apple SpeechAnalyzer unless Parakeet MLX cache is already present.
            self.engine = TranscriptionService.hasCachedParakeetModel() ? .parakeetMLX : .appleSpeech
        }

        let savedLang = UserDefaults.standard.string(forKey: "transcriptionLanguage") ?? TranscriptionLanguage.auto.rawValue
        self.language = TranscriptionLanguage(rawValue: savedLang) ?? .auto

        let savedFmt = UserDefaults.standard.string(forKey: "transcriptionFormat") ?? TranscriptionFormat.txt.rawValue
        self.format = TranscriptionFormat(rawValue: savedFmt) ?? .txt

        let savedFont = UserDefaults.standard.double(forKey: "resultFontSize")
        self.fontSize = savedFont > 0 ? savedFont : 13

        if UserDefaults.standard.object(forKey: "autoCopyEnabled") == nil {
            self.autoCopyEnabled = true
        } else {
            self.autoCopyEnabled = UserDefaults.standard.bool(forKey: "autoCopyEnabled")
        }

        self.isHistoryPresented = UserDefaults.standard.bool(forKey: "isHistoryPresented")
    }

    var isProcessing: Bool {
        if case .processing = state { return true }
        return false
    }

    var hasResult: Bool {
        if case .result = state { return true }
        return false
    }

    var isCombinedBatchView: Bool {
        batchResults.count > 1 && selectedBatchItemID == nil
    }

    var isResultEmpty: Bool {
        resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var exportContentType: UTType {
        UTType(filenameExtension: resultFormat.rawValue) ?? .plainText
    }

    var exportDefaultFilename: String {
        guard case .result(let fileName) = state else { return "Transcript" }
        return URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
    }

    func setResult(
        text: String,
        fileName: String,
        format: TranscriptionFormat,
        historyID: UUID?,
        sourceURL: URL?,
        summary: String? = nil
    ) {
        resultGeneration = UUID()
        autoSaveTask?.cancel()
        batchResults = []
        selectedBatchItemID = nil
        prePolishText = nil
        aiSummary = summary
        aiSummaryTitle = fileName
        originalResultText = text
        resultText = text
        resultFormat = format
        currentHistoryID = historyID
        currentFileURL = sourceURL
        state = .result(fileName: fileName)
        if summary == nil {
            aiSummaryDismissGeneration += 1
        }
    }

    func setBatchResults(_ items: [BatchResultItem], title: String) {
        guard !items.isEmpty else { return }
        if items.count == 1, let only = items.first {
            setResult(
                text: only.text,
                fileName: only.fileName,
                format: only.format,
                historyID: only.historyID,
                sourceURL: only.sourceURL,
                summary: only.aiSummary
            )
            return
        }
        resultGeneration = UUID()
        autoSaveTask?.cancel()
        batchResults = items
        selectedBatchItemID = nil
        prePolishText = nil
        let combinedSummary = Self.combinedSummaries(items)
        aiSummary = combinedSummary
        aiSummaryTitle = title
        let combined = Self.combineBatch(items)
        originalResultText = combined
        resultText = combined
        resultFormat = items.first?.format ?? .txt
        currentHistoryID = nil
        currentFileURL = nil
        state = .result(fileName: title)
        if combinedSummary == nil {
            aiSummaryDismissGeneration += 1
        }
    }

    func selectBatchItem(
        _ id: UUID?,
        batchTitle: String,
        vocabulary: VocabularyStore,
        history: HistoryStore
    ) {
        guard batchResults.count > 1, !isAIPolishing else { return }
        commitEdits(to: vocabulary, history: history)
        resultGeneration = UUID()
        prePolishText = nil
        selectedBatchItemID = id
        if let id, let item = batchResults.first(where: { $0.id == id }) {
            originalResultText = item.text
            resultText = item.text
            resultFormat = item.format
            currentHistoryID = item.historyID
            currentFileURL = item.sourceURL
            aiSummary = item.aiSummary
            aiSummaryTitle = item.fileName
            state = .result(fileName: item.fileName)
        } else {
            aiSummary = Self.combinedSummaries(batchResults)
            aiSummaryTitle = batchTitle
            let combined = Self.combineBatch(batchResults)
            originalResultText = combined
            resultText = combined
            resultFormat = batchResults.first?.format ?? .txt
            currentHistoryID = nil
            currentFileURL = nil
            state = .result(fileName: batchTitle)
        }
        if aiSummary == nil {
            aiSummaryDismissGeneration += 1
        }
    }

    static func combinedSummaries(_ items: [BatchResultItem]) -> String? {
        let parts = items.compactMap { item -> String? in
            guard let summary = item.aiSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !summary.isEmpty else { return nil }
            return "\(item.fileName):\n\(summary)"
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    static func combineBatch(_ items: [BatchResultItem]) -> String {
        let allSRT = items.allSatisfy { $0.format == .srt }
        if allSRT {
            // Renumber SRT cues sequentially so the combined file stays valid SRT.
            var cueIndex = 1
            var outBlocks: [String] = []
            for item in items {
                let rawBlocks = item.text
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .components(separatedBy: "\n\n")
                for block in rawBlocks {
                    let lines = block.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    guard lines.count >= 2 else { continue }
                    let bodyLines: [String]
                    if Int(lines[0].trimmingCharacters(in: .whitespaces)) != nil && lines[1].contains("-->") {
                        bodyLines = Array(lines.dropFirst())
                    } else {
                        bodyLines = lines
                    }
                    outBlocks.append((["\(cueIndex)"] + bodyLines).joined(separator: "\n"))
                    cueIndex += 1
                }
            }
            return outBlocks.joined(separator: "\n\n")
        }
        return items.compactMap { item -> String? in
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return "— \(item.fileName) —\n\n\(trimmed)"
        }
        .joined(separator: "\n\n\n")
    }

    func openHistoryItem(
        _ item: TranscriptionHistoryItem,
        vocabulary: VocabularyStore,
        history: HistoryStore
    ) {
        guard !isAIPolishing else { return }
        commitEdits(to: vocabulary, history: history)
        copied = false
        setResult(
            text: item.text,
            fileName: item.fileName,
            format: item.format,
            historyID: item.id,
            sourceURL: item.sourceURL,
            summary: item.aiSummary
        )
    }

    func scheduleAutoSave(to history: HistoryStore) {
        guard hasResult, !isCombinedBatchView, !isAIPolishing,
              resultText != originalResultText,
              let historyID = currentHistoryID else { return }
        let textSnapshot = resultText
        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, self.currentHistoryID == historyID else { return }
            history.updateText(id: historyID, newText: textSnapshot)
            if let selectedID = self.selectedBatchItemID,
               let idx = self.batchResults.firstIndex(where: { $0.id == selectedID }) {
                self.batchResults[idx].text = textSnapshot
            }
        }
    }

    func commitEdits(to vocabulary: VocabularyStore, history: HistoryStore) {
        autoSaveTask?.cancel()
        guard hasResult, !isCombinedBatchView, !originalResultText.isEmpty, resultText != originalResultText else {
            return
        }
        if resultFormat == .txt {
            vocabulary.learnAsync(original: originalResultText, edited: resultText)
        }
        if let historyID = currentHistoryID {
            history.updateText(id: historyID, newText: resultText)
        }
        if let selectedID = selectedBatchItemID,
           let idx = batchResults.firstIndex(where: { $0.id == selectedID }) {
            batchResults[idx].text = resultText
        }
        originalResultText = resultText
    }

    func restorePrePolishText(history: HistoryStore) {
        guard let previous = prePolishText, hasResult, !isAIPolishing else { return }
        resultText = previous
        originalResultText = previous
        prePolishText = nil
        if let historyID = currentHistoryID {
            history.updateText(id: historyID, newText: previous)
        }
        if let selectedID = selectedBatchItemID,
           let idx = batchResults.firstIndex(where: { $0.id == selectedID }) {
            batchResults[idx].text = previous
        }
    }

    func handleDeletedHistoryItems(_ ids: Set<UUID>) {
        if let currentHistoryID, ids.contains(currentHistoryID) {
            self.currentHistoryID = nil
        }
        for i in batchResults.indices {
            if let hid = batchResults[i].historyID, ids.contains(hid) {
                batchResults[i] = BatchResultItem(
                    id: batchResults[i].id,
                    fileName: batchResults[i].fileName,
                    text: batchResults[i].text,
                    format: batchResults[i].format,
                    historyID: nil,
                    sourceURL: batchResults[i].sourceURL,
                    aiSummary: batchResults[i].aiSummary
                )
            }
        }
    }

    func enqueue(_ files: [QueuedFile]) -> Bool {
        guard !files.isEmpty else { return false }
        pendingQueue.append(contentsOf: files)
        if isQueueRunning {
            queueTotal += files.count
            return false
        } else {
            isQueueRunning = true
            activeQueueRunID = UUID()
            queueCurrent = 0
            queueTotal = pendingQueue.count
            return true
        }
    }

    func nextQueuedFile(runID: UUID) -> QueuedFile? {
        guard activeQueueRunID == runID, !pendingQueue.isEmpty else { return nil }
        queueCurrent += 1
        return pendingQueue.removeFirst()
    }

    func finishQueue(runID: UUID) {
        guard activeQueueRunID == runID else { return }
        activeQueueRunID = nil
        activeQueueTask = nil
        isQueueRunning = false
        queueCurrent = 0
        queueTotal = 0
    }

    func clearQueue() {
        for item in pendingQueue where item.cleanupAfter {
            try? FileManager.default.removeItem(at: item.url)
        }
        pendingQueue.removeAll()
        activeQueueTask?.cancel()
        activeQueueTask = nil
        activeQueueRunID = nil
        isQueueRunning = false
        queueCurrent = 0
        queueTotal = 0
    }

    var canPolishWithAI: Bool {
        guard hasResult, !isResultEmpty, !isProcessing, !isAIPolishing,
              resultFormat == .txt, !isCombinedBatchView else { return false }
        return true
    }

    func polishCurrentResult(using ai: AIManager, vocabulary: VocabularyStore, history: HistoryStore) async {
        guard canPolishWithAI, ai.isConfiguredForUI else { return }
        commitEdits(to: vocabulary, history: history)

        let sourceText = resultText
        let targetHistoryID = currentHistoryID
        let targetBatchItemID = selectedBatchItemID
        let targetGeneration = resultGeneration
        let targetFileName: String = {
            if case .result(let name) = state { return name }
            return ""
        }()
        let l10n = L10n(language: uiLanguage)
        let isRu = l10n.isRu

        isAIPolishing = true
        defer { isAIPolishing = false }

        do {
            let result = try await ai.polish(text: sourceText)
            guard !Task.isCancelled,
                  hasResult,
                  resultGeneration == targetGeneration,
                  currentHistoryID == targetHistoryID,
                  selectedBatchItemID == targetBatchItemID else { return }

            let polished = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !polished.isEmpty else {
                aiMessage = AIError.emptyResponse.description(isRu: isRu)
                return
            }

            prePolishText = sourceText
            resultText = polished
            originalResultText = polished

            if let targetHistoryID {
                history.updateText(id: targetHistoryID, newText: polished)
                if let summary = result.summary {
                    history.updateSummary(id: targetHistoryID, summary: summary)
                }
            }
            if let targetBatchItemID,
               let idx = batchResults.firstIndex(where: { $0.id == targetBatchItemID }) {
                batchResults[idx].text = polished
                if let summary = result.summary {
                    batchResults[idx].aiSummary = summary
                }
            }
            if let summary = result.summary {
                aiSummary = summary
                aiSummaryTitle = targetFileName
                aiSummaryAutoShowGeneration += 1
            }
            if result.fallbackChunks > 0 {
                aiMessage = l10n.aiFallbackNotice(chunks: result.fallbackChunks)
            } else if result.summaryFailed {
                aiMessage = l10n.aiSummaryUnavailable
            }
            HapticEngine.shared.transcriptionSuccess()
        } catch let error as AIError {
            if error != .cancelled {
                aiMessage = error.description(isRu: isRu)
            }
        } catch is CancellationError {
            // Keep existing text untouched on cancel.
        } catch {
            aiMessage = error.localizedDescription
        }
    }

    func reset() {
        autoSaveTask?.cancel()
        copiedResetTask?.cancel()
        resultGeneration = UUID()
        copied = false
        isAIPolishing = false
        prePolishText = nil
        aiMessage = nil
        aiSummary = nil
        aiSummaryTitle = ""
        aiSummaryDismissGeneration += 1
        isFindPresented = false
        resultText = ""
        originalResultText = ""
        currentFileURL = nil
        currentHistoryID = nil
        batchResults = []
        selectedBatchItemID = nil
        clearQueue()
        state = .idle
    }

    func revealCurrentFileInFinder() {
        guard let url = currentFileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            aiMessage = L10n(language: uiLanguage).fileMissingNotice
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyCurrentResult() {
        guard hasResult, !isResultEmpty else { return }
        copyToPasteboard(resultText)
    }

    func pasteFileFromClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let supported = urls.filter { MediaFileFilter.isSupported($0) }
            if !supported.isEmpty {
                onOpenFiles?(supported)
            } else if !urls.isEmpty {
                HapticEngine.shared.error()
                aiMessage = L10n(language: uiLanguage).unsupportedDropNotice
            }
        }
    }

    func copyToPasteboard(_ text: String, silent: Bool = false) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if !silent {
            HapticEngine.shared.copied()
        }
        copied = true
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }

    func presentOpenPanel() {
        isFileImporterPresented = true
    }

    func saveResultToFile() {
        guard hasResult, !isResultEmpty else { return }
        isFileExporterPresented = true
    }
}

private extension View {
    @ViewBuilder
    func optionalNavigationDocument(_ url: URL?) -> some View {
        if let url {
            self.navigationDocument(url)
        } else {
            self
        }
    }
}

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismissWindow) private var dismissWindow
    @ObservedObject var service: TranscriptionService
    let nativeSpeech: NativeSpeechService
    @ObservedObject var recorder: AudioRecorder
    let vocabulary: VocabularyStore
    let history: HistoryStore
    @ObservedObject var ai: AIManager
    @ObservedObject var modelManager: ModelManager
    @ObservedObject var vm: ContentViewModel
    let appDelegate: AppDelegate

    private var l10n: L10n { L10n(language: vm.uiLanguage) }

    var body: some View {
        Group {
            if recorder.isRecording {
                recordingView
            } else {
                switch vm.state {
                case .idle:
                    idleView
                case .processing(let fileName, let startedAt):
                    processingView(fileName: fileName, startedAt: startedAt)
                case .result:
                    resultView
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(toolbarTitle)
        .navigationSubtitle(toolbarSubtitle)
        .optionalNavigationDocument(vm.currentFileURL)
        .toolbarTitleMenu {
            if vm.hasResult && !recorder.isRecording {
                if vm.batchResults.count > 1 {
                    Picker(
                        l10n.allFiles(vm.batchResults.count),
                        selection: Binding<UUID?>(
                            get: { vm.selectedBatchItemID },
                            set: { newID in
                                vm.selectBatchItem(
                                    newID,
                                    batchTitle: l10n.filesCountTitle(vm.batchResults.count),
                                    vocabulary: vocabulary,
                                    history: history
                                )
                            }
                        )
                    ) {
                        Text(l10n.allFiles(vm.batchResults.count))
                            .tag(UUID?.none)
                        Divider()
                        ForEach(vm.batchResults) { item in
                            Text(item.fileName)
                                .tag(Optional(item.id))
                        }
                    }
                    .pickerStyle(.inline)
                    .disabled(vm.isAIPolishing)

                    Divider()
                }

                Button(l10n.saveResult, systemImage: "square.and.arrow.down") {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.saveResultToFile()
                }
                .disabled(vm.isResultEmpty || vm.isAIPolishing)

                if ai.config.isEnabled {
                    Button(l10n.aiPolishButton, systemImage: "sparkles") {
                        Task { await vm.polishCurrentResult(using: ai, vocabulary: vocabulary, history: history) }
                    }
                    .disabled(!vm.canPolishWithAI || !ai.isConfiguredForUI)
                }

                if vm.prePolishText != nil && !vm.isAIPolishing {
                    Button(l10n.aiRestoreOriginal, systemImage: "arrow.uturn.backward") {
                        vm.restorePrePolishText(history: history)
                    }
                }

                if vm.currentFileURL != nil {
                    Button(l10n.revealInFinder, systemImage: "folder") {
                        vm.revealCurrentFileInFinder()
                    }
                }

                Divider()

                Button(l10n.newFile, systemImage: "plus") {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.reset()
                }
                .disabled(vm.isAIPolishing)
            }
        }
        .toolbar {
            if vm.hasResult && !recorder.isRecording {
                ToolbarItemGroup(placement: .automatic) {
                    Button {
                        vm.commitEdits(to: vocabulary, history: history)
                        vm.reset()
                    } label: {
                        Label(l10n.newFile, systemImage: "plus")
                    }
                    .help("\(l10n.newFile) (⌘N)")
                    .disabled(vm.isAIPolishing)

                    if ai.config.isEnabled {
                        Button {
                            Task { await vm.polishCurrentResult(using: ai, vocabulary: vocabulary, history: history) }
                        } label: {
                            if vm.isAIPolishing {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityLabel(l10n.polishing)
                            } else {
                                Label(l10n.aiPolishButton, systemImage: "sparkles")
                            }
                        }
                        .help(l10n.aiPolishButton)
                        .disabled(!vm.canPolishWithAI || !ai.isConfiguredForUI)
                    }

                    if vm.aiSummary != nil {
                        Button {
                            openWindow(id: "ai-summary")
                        } label: {
                            Label(l10n.aiShowSummary, systemImage: "text.magnifyingglass")
                        }
                        .help(l10n.aiShowSummary)
                    }

                    if !vm.isResultEmpty {
                        ShareLink(
                            item: vm.resultText,
                            preview: SharePreview(toolbarTitle)
                        ) {
                            Label(l10n.shareHelp, systemImage: "square.and.arrow.up")
                        }
                        .help(l10n.shareHelp)
                        .disabled(vm.isAIPolishing)
                        .simultaneousGesture(TapGesture().onEnded {
                            vm.commitEdits(to: vocabulary, history: history)
                        })
                    }

                    Button {
                        vm.commitEdits(to: vocabulary, history: history)
                        vm.saveResultToFile()
                    } label: {
                        Label(l10n.saveResult, systemImage: "square.and.arrow.down")
                    }
                    .help(l10n.saveHelp)
                    .disabled(vm.isResultEmpty || vm.isAIPolishing)
                }
                .visibilityPriority(.low)

                ToolbarItem(placement: .primaryAction) {
                    Button {
                        vm.commitEdits(to: vocabulary, history: history)
                        vm.copyToPasteboard(vm.resultText)
                    } label: {
                        Label(
                            vm.copied ? l10n.copied : l10n.copy,
                            systemImage: vm.copied ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .help("\(l10n.copy) (⇧⌘C)")
                    .disabled(vm.isResultEmpty)
                }
                .visibilityPriority(.high)

                ToolbarSpacer(.fixed)
            }

            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $vm.isHistoryPresented) {
                    Label(l10n.historyTitle, systemImage: "clock.arrow.circlepath")
                }
                .help("\(l10n.historyTitle) (⌘Y)")
                .disabled(recorder.isRecording)
            }
            .visibilityPriority(.init(higherThan: .high))
        }
        .inspector(isPresented: $vm.isHistoryPresented) {
            HistoryView(
                history: history,
                activeItemID: vm.currentHistoryID,
                l10n: l10n,
                onSelect: { item in
                    vm.openHistoryItem(item, vocabulary: vocabulary, history: history)
                },
                onCopy: { item in
                    vm.copyToPasteboard(item.text)
                },
                onDeleteActive: { ids in
                    vm.handleDeletedHistoryItems(ids)
                },
                onClearAll: {
                    vm.currentHistoryID = nil
                }
            )
            .inspectorColumnWidth(min: 230, ideal: 270, max: 360)
        }
        .fileImporter(
            isPresented: $vm.isFileImporterPresented,
            allowedContentTypes: MediaFileFilter.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                enqueueURLs(urls)
            case .failure(let error):
                HapticEngine.shared.error()
                vm.showOpenMicSettingsButton = false
                vm.errorMessage = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $vm.isFileExporterPresented,
            document: TranscriptDocument(text: vm.resultText),
            contentType: vm.exportContentType,
            defaultFilename: vm.exportDefaultFilename
        ) { result in
            switch result {
            case .success:
                HapticEngine.shared.saved()
            case .failure(let error):
                HapticEngine.shared.error()
                vm.showOpenMicSettingsButton = false
                vm.errorMessage = error.localizedDescription
            }
        }
        .dropDestination(for: DroppedMediaFile.self) { droppedItems, _ in
            guard !recorder.isRecording && !vm.isAIPolishing else {
                for item in droppedItems where item.cleanupAfter {
                    try? FileManager.default.removeItem(at: item.url)
                }
                return false
            }
            var accepted: [QueuedFile] = []
            var rejectedCount = 0
            for item in droppedItems {
                if MediaFileFilter.isSupported(item.url) {
                    accepted.append(
                        QueuedFile(
                            url: item.url,
                            displayName: item.displayName,
                            cleanupAfter: item.cleanupAfter
                        )
                    )
                } else {
                    rejectedCount += 1
                    if item.cleanupAfter {
                        try? FileManager.default.removeItem(at: item.url)
                    }
                }
            }
            guard !accepted.isEmpty else {
                if rejectedCount > 0 {
                    HapticEngine.shared.error()
                    vm.aiMessage = l10n.unsupportedDropNotice
                }
                return false
            }
            HapticEngine.shared.dropAccepted()
            enqueueAndStart(accepted)
            return true
        } isTargeted: { targeted in
            vm.isDropTargeted = targeted
            if targeted && !recorder.isRecording && !vm.isAIPolishing {
                HapticEngine.shared.dropHoverEnter()
            }
        }
        .onChange(of: vm.isHistoryPresented) { _, presented in
            if presented {
                // Defer edit commit slightly so the inspector slide-in starts with zero main-thread hitch.
                Task { @MainActor in
                    await Task.yield()
                    vm.commitEdits(to: vocabulary, history: history)
                }
            }
        }
        .onChange(of: vm.resultText) { _, _ in
            vm.scheduleAutoSave(to: history)
        }
        .onChange(of: vm.language) { _, _ in
            HapticEngine.shared.stepDetent()
        }
        .onChange(of: vm.format) { _, _ in
            HapticEngine.shared.stepDetent()
        }
        .onChange(of: vm.aiSummaryAutoShowGeneration) { _, _ in
            if vm.aiSummary != nil && NSApp.isActive {
                openWindow(id: "ai-summary")
            }
        }
        .onChange(of: vm.aiSummaryDismissGeneration) { _, _ in
            dismissWindow(id: "ai-summary")
        }
        .onAppear {
            appDelegate.onRequestShowWindow = {
                openWindow(id: "main")
            }
            vm.onOpenFiles = { urls in
                enqueueURLs(urls)
            }
            recorder.onRecordingError = { message in
                HapticEngine.shared.error()
                vm.showOpenMicSettingsButton = false
                vm.errorMessage = message
            }
            if let warn = history.loadWarning {
                vm.aiMessage = warn
                history.loadWarning = nil
            } else if let warn = vocabulary.loadWarning {
                vm.aiMessage = warn
                vocabulary.loadWarning = nil
            }
            modelManager.refresh()
            consumeAndHandlePendingTrigger()
        }
        .alert(l10n.errorTitle, isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: {
                if !$0 {
                    vm.errorMessage = nil
                    vm.showOpenMicSettingsButton = false
                }
            }
        )) {
            if vm.showOpenMicSettingsButton {
                Button(l10n.openSystemSettings) {
                    AudioRecorder.openMicrophonePrivacySettings()
                    vm.errorMessage = nil
                    vm.showOpenMicSettingsButton = false
                }
            }
            Button(l10n.ok, role: .cancel) {
                vm.errorMessage = nil
                vm.showOpenMicSettingsButton = false
            }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .alert(l10n.noticeTitle, isPresented: Binding(
            get: { vm.aiMessage != nil },
            set: { if !$0 { vm.aiMessage = nil } }
        )) {
            Button(l10n.ok, role: .cancel) { vm.aiMessage = nil }
        } message: {
            Text(vm.aiMessage ?? "")
        }
        .alert(l10n.urlConfirmTitle, isPresented: Binding(
            get: { vm.pendingExternalURLs != nil },
            set: { if !$0 { vm.pendingExternalURLs = nil } }
        )) {
            Button(l10n.cancel, role: .cancel) {
                vm.pendingExternalURLs = nil
            }
            Button(l10n.urlConfirmAction) {
                let urls = vm.pendingExternalURLs ?? []
                vm.pendingExternalURLs = nil
                enqueueURLs(urls)
            }
        } message: {
            let paths = (vm.pendingExternalURLs ?? []).map { $0.path }.joined(separator: "\n")
            Text(l10n.urlConfirmMessage(path: paths, sendsToAI: ai.config.isEnabled && ai.config.autoPolish && ai.isConfiguredForUI))
        }
        .onDisappear {
            vm.commitEdits(to: vocabulary, history: history)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAudioFileURL)) { note in
            _ = appDelegate.consumePendingTrigger()
            guard !recorder.isRecording && !vm.isAIPolishing else { return }
            if let urls = note.object as? [URL], !urls.isEmpty {
                let fromScheme = (note.userInfo?["requiresConfirmation"] as? Bool) == true
                if fromScheme {
                    vm.pendingExternalURLs = urls
                } else {
                    enqueueURLs(urls)
                }
            } else if let url = note.object as? URL {
                enqueueURLs([url])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerOpenPanel)) { _ in
            _ = appDelegate.consumePendingTrigger()
            if !recorder.isRecording && !vm.isAIPolishing {
                vm.presentOpenPanel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerVoiceRecord)) { _ in
            _ = appDelegate.consumePendingTrigger()
            toggleVoiceRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillTerminate)) { _ in
            recorder.cancelRecording()
            ai.cancelPolish()
            modelManager.cancelDownload()
            vm.commitEdits(to: vocabulary, history: history)
            history.flushSync()
            vocabulary.flushSync()
            service.shutdown()
            nativeSpeech.cancel()
        }
    }

    private func consumeAndHandlePendingTrigger() {
        guard let pending = appDelegate.consumePendingTrigger() else { return }
        switch pending {
        case .openFiles(let urls, let requiresConfirmation):
            guard !recorder.isRecording && !vm.isAIPolishing else { return }
            if requiresConfirmation {
                vm.pendingExternalURLs = urls
            } else {
                enqueueURLs(urls)
            }
        case .openPanel:
            if !recorder.isRecording && !vm.isAIPolishing {
                vm.presentOpenPanel()
            }
        case .voiceRecord:
            toggleVoiceRecording()
        }
    }

    private var toolbarTitle: String {
        switch vm.state {
        case .idle:
            return "Transcribe"
        case .processing(let fileName, _), .result(let fileName):
            return fileName
        }
    }

    private var toolbarSubtitle: String {
        guard vm.hasResult else { return "" }
        if vm.batchResults.count > 1 {
            if let selectedID = vm.selectedBatchItemID,
               let index = vm.batchResults.firstIndex(where: { $0.id == selectedID }) {
                return "\(l10n.queueProgress(current: index + 1, total: vm.batchResults.count)) · \(vm.resultFormat.displayName)"
            }
            return "\(l10n.allFiles(vm.batchResults.count)) · \(vm.resultFormat.displayName)"
        }
        return vm.resultFormat.displayName
    }

    // MARK: - State 1: Idle / Drop Zone

    private var idleView: some View {
        ContentUnavailableView {
            if reduceMotion {
                Label(l10n.dropPrompt, systemImage: "waveform")
            } else {
                Label(l10n.dropPrompt, systemImage: "waveform")
                    .symbolEffect(.bounce, value: vm.isDropTargeted)
            }
        } actions: {
            GlassEffectContainer {
                HStack(spacing: 10) {
                    Button(l10n.chooseFile) {
                        vm.presentOpenPanel()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)

                    Button {
                        toggleVoiceRecording()
                    } label: {
                        Label(l10n.recordVoice, systemImage: "mic.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .help("\(l10n.recordVoice) (⌘R)")
                    .accessibilityLabel(l10n.recordVoice)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vm.isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
        .overlay {
            if vm.isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .safeAreaBar(edge: .bottom) {
            if vm.engine == .parakeetMLX && modelManager.isDownloading {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(modelManager.downloadStatusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button(l10n.cancel) {
                        modelManager.cancelDownload()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else if vm.engine == .parakeetMLX, let env = modelManager.env, !env.isReady {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(env.pythonPath == nil || !env.hasMlxAudio ? l10n.setupMissingDeps : l10n.setupMissingModel)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button(l10n.useAppleSpeechButton) {
                        vm.engine = .appleSpeech
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                    if modelManager.canDownloadModel {
                        Button(l10n.downloadModel) {
                            modelManager.downloadModel(isRu: l10n.isRu)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    } else {
                        Button(l10n.copyInstallCommand) {
                            vm.copyToPasteboard(ModelManager.installCommand)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .opacity(appearsActive ? 1.0 : 0.85)
    }

    // MARK: - State 1.5: Voice Recording

    private var recordingView: some View {
        let startedAt = recorder.recordingStartedAt ?? Date()
        return VStack(spacing: 14) {
            Spacer()
            Group {
                if reduceMotion {
                    Image(systemName: "record.circle")
                        .font(.system(size: 40))
                        .foregroundStyle(.red)
                } else {
                    Image(systemName: "record.circle")
                        .font(.system(size: 40))
                        .foregroundStyle(.red)
                        .symbolEffect(.pulse, options: .repeating)
                }
            }
            .accessibilityHidden(true)

            Text(l10n.recordingNow)
                .font(.title3.weight(.semibold))

            Text(startedAt, style: .timer)
                .font(.body)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityLabel(l10n.recordingNow)

            MicLevelBar(meter: recorder.meter, label: l10n.micLevelLabel)

            GlassEffectContainer {
                HStack(spacing: 10) {
                    Button(l10n.cancel) {
                        recorder.cancelRecording()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)

                    Button(l10n.stopRecording) {
                        finishVoiceRecording()
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleVoiceRecording() {
        guard !vm.isProcessing && !vm.isAIPolishing else { return }
        if recorder.isRecording {
            finishVoiceRecording()
        } else {
            Task {
                do {
                    try await recorder.startRecording(isRu: l10n.isRu)
                    if recorder.isRecording {
                        HapticEngine.shared.recordStart()
                    }
                } catch {
                    HapticEngine.shared.error()
                    vm.showOpenMicSettingsButton = recorder.isPermissionDenied
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func finishVoiceRecording() {
        guard let url = recorder.stopRecording() else { return }
        HapticEngine.shared.recordStop()
        enqueueAndStart([QueuedFile(url: url, displayName: l10n.voiceRecordingTitle, cleanupAfter: true)])
    }

    // MARK: - State 2: Progress

    private func processingView(fileName: String, startedAt: Date) -> some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView()
                .controlSize(.regular)
                .accessibilityLabel(localizedStatus)

            Text(fileName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 24)

            if vm.queueTotal > 1 {
                Text(l10n.queueProgress(current: vm.queueCurrent, total: vm.queueTotal))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                ProgressView(
                    value: Double(max(0, vm.queueCurrent - 1)),
                    total: Double(vm.queueTotal)
                )
                .progressViewStyle(.linear)
                .frame(maxWidth: 200)
                .accessibilityLabel(l10n.queueProgress(current: vm.queueCurrent, total: vm.queueTotal))
            }

            HStack(spacing: 6) {
                Text(localizedStatus)
                Text(startedAt, style: .timer)
                    .monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            if vm.engine == .appleSpeech {
                NativeLivePreviewView(preview: nativeSpeech.preview)
            }

            Button(l10n.cancel) {
                vm.clearQueue()
                service.cancel()
                nativeSpeech.cancel()
                ai.cancelPolish()
                vm.reset()
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var localizedStatus: String {
        if vm.isAIPolishing {
            if let progress = ai.polishProgress {
                return l10n.aiProgress(current: progress.current, total: progress.total)
            }
            return l10n.polishing
        }
        switch service.status {
        case .loading: return l10n.loadingModel
        case .warming: return l10n.warmingUpModel
        case .idle, .transcribing: return l10n.transcribing
        }
    }

    // MARK: - State 3: Result

    @ViewBuilder
    private var resultView: some View {
        if vm.isResultEmpty {
            ContentUnavailableView(
                l10n.noSpeechDetected,
                systemImage: "waveform.slash"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.isCombinedBatchView || vm.isAIPolishing {
            // Read-only selectable view prevents lost edits in combined view and
            // lets users read/scroll/copy while AI polishing runs.
            ScrollView {
                Text(vm.resultText)
                    .font(vm.resultFormat == .srt
                          ? .system(size: vm.fontSize, design: .monospaced)
                          : .system(size: vm.fontSize))
                    .lineSpacing(max(2, vm.fontSize * 0.25))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .bottom) {
                if vm.isAIPolishing {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(l10n.polishing)
                        Text(ai.polishProgress.map { l10n.aiProgress(current: $0.current, total: $0.total) } ?? l10n.polishing)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(l10n.cancel) {
                            ai.cancelPolish()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                } else if vm.isCombinedBatchView {
                    Text(l10n.readOnlyBatchHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                }
            }
        } else {
            TextEditor(text: $vm.resultText)
                .font(vm.resultFormat == .srt
                      ? .system(size: vm.fontSize, design: .monospaced)
                      : .system(size: vm.fontSize))
                .lineSpacing(max(2, vm.fontSize * 0.25))
                .autocorrectionDisabled(vm.resultFormat == .srt)
                .contentMargins(14)
                .scrollEdgeEffectStyle(.soft, for: .all)
                .findNavigator(isPresented: $vm.isFindPresented)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Transcription Queue

    private func enqueueURLs(_ urls: [URL]) {
        let supported = urls.filter { MediaFileFilter.isSupported($0) }
        if supported.isEmpty && !urls.isEmpty {
            HapticEngine.shared.error()
            vm.aiMessage = l10n.unsupportedDropNotice
            return
        }
        let items = supported.map { QueuedFile(url: $0, displayName: $0.lastPathComponent, cleanupAfter: false) }
        enqueueAndStart(items)
    }

    private func enqueueAndStart(_ items: [QueuedFile]) {
        guard !items.isEmpty else { return }
        let shouldStartLoop = vm.enqueue(items)
        guard shouldStartLoop, let runID = vm.activeQueueRunID else { return }

        vm.commitEdits(to: vocabulary, history: history)
        vm.copied = false

        let task = Task {
            await processQueue(runID: runID)
        }
        vm.activeQueueTask = task
    }

    private func processQueue(runID: UUID) async {
        var completedItems: [BatchResultItem] = []
        var errors: [String] = []
        var aiNotices: [String] = []
        var wasCancelled = false

        while let item = vm.nextQueuedFile(runID: runID) {
            if Task.isCancelled || vm.activeQueueRunID != runID {
                if item.cleanupAfter { try? FileManager.default.removeItem(at: item.url) }
                wasCancelled = true
                break
            }

            let persistedSourceURL = item.cleanupAfter ? nil : item.url
            vm.currentFileURL = persistedSourceURL
            vm.currentHistoryID = nil
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                vm.state = .processing(fileName: item.displayName, startedAt: Date())
            }

            let selectedLang = vm.language
            let selectedFormat = vm.format
            let didAccessSecurityScope = item.url.startAccessingSecurityScopedResource()

            defer {
                if didAccessSecurityScope {
                    item.url.stopAccessingSecurityScopedResource()
                }
                if item.cleanupAfter {
                    try? FileManager.default.removeItem(at: item.url)
                }
            }

            do {
                let selectedEngine = vm.engine
                let rawText: String
                switch selectedEngine {
                case .parakeetMLX:
                    rawText = try await service.transcribe(
                        fileURL: item.url,
                        format: selectedFormat,
                        language: selectedLang
                    )
                case .appleSpeech:
                    rawText = try await nativeSpeech.transcribe(
                        fileURL: item.url,
                        format: selectedFormat,
                        language: selectedLang,
                        isRu: l10n.isRu
                    )
                }
                let cleaned = selectedFormat == .txt
                    ? await vocabulary.processTranscriptionAsync(rawText, language: selectedLang)
                    : rawText

                var finalText = cleaned
                var fileSummary: String?
                let trimmedCleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                if selectedFormat == .txt, ai.config.autoPolish, ai.isConfiguredForUI, !trimmedCleaned.isEmpty {
                    vm.isAIPolishing = true
                    defer { vm.isAIPolishing = false }
                    do {
                        let polished = try await ai.polish(text: cleaned)
                        let polishedTrimmed = polished.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !polishedTrimmed.isEmpty {
                            finalText = polished.text
                            fileSummary = polished.summary
                        }
                        if polished.fallbackChunks > 0 {
                            aiNotices.append("\(item.displayName): \(l10n.aiFallbackNotice(chunks: polished.fallbackChunks))")
                        } else if polished.summaryFailed {
                            aiNotices.append("\(item.displayName): \(l10n.aiSummaryUnavailable)")
                        }
                    } catch let error as AIError {
                        if error == .cancelled {
                            wasCancelled = true
                            break
                        }
                        aiNotices.append("\(item.displayName): \(error.description(isRu: l10n.isRu))")
                    } catch is CancellationError {
                        wasCancelled = true
                        break
                    } catch {
                        aiNotices.append("\(item.displayName): \(error.localizedDescription)")
                    }
                }

                let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                let historyID: UUID? = trimmed.isEmpty ? nil : history.add(
                    fileName: item.displayName,
                    sourceURL: persistedSourceURL,
                    text: finalText,
                    format: selectedFormat,
                    language: selectedLang,
                    aiSummary: fileSummary
                ).id

                completedItems.append(
                    BatchResultItem(
                        id: UUID(),
                        fileName: item.displayName,
                        text: finalText,
                        format: selectedFormat,
                        historyID: historyID,
                        sourceURL: persistedSourceURL,
                        aiSummary: fileSummary
                    )
                )
            } catch TranscriptionError.cancelled {
                wasCancelled = true
                break
            } catch NativeSpeechError.cancelled {
                wasCancelled = true
                break
            } catch let error as TranscriptionError {
                errors.append("\(item.displayName): \(error.description(isRu: l10n.isRu))")
            } catch {
                errors.append("\(item.displayName): \(error.localizedDescription)")
            }
        }

        // Guard against an unwinding cancelled queue clobbering a newly started queue.
        guard vm.activeQueueRunID == runID else { return }
        vm.finishQueue(runID: runID)

        if wasCancelled {
            if completedItems.isEmpty {
                vm.currentFileURL = nil
                vm.state = .idle
            } else {
                vm.setBatchResults(completedItems, title: l10n.filesCountTitle(completedItems.count))
            }
            return
        }

        if !completedItems.isEmpty {
            let hasAnySummary = completedItems.contains { $0.aiSummary != nil }
            vm.setBatchResults(completedItems, title: l10n.filesCountTitle(completedItems.count))
            if hasAnySummary && NSApp.isActive {
                vm.aiSummaryAutoShowGeneration += 1
            }
            // Do not overwrite user's clipboard when some files in the batch failed.
            if vm.autoCopyEnabled && errors.isEmpty && !vm.isResultEmpty {
                vm.copyToPasteboard(vm.resultText, silent: true)
            }
            HapticEngine.shared.transcriptionSuccess()
            if !NSApp.isActive {
                NSApp.requestUserAttention(.informationalRequest)
            }
        } else {
            vm.currentFileURL = nil
            vm.state = .idle
        }

        if !errors.isEmpty {
            HapticEngine.shared.error()
            vm.showOpenMicSettingsButton = false
            vm.errorMessage = formatPreviewList(errors)
        }

        if !aiNotices.isEmpty {
            vm.aiMessage = formatPreviewList(aiNotices)
        }
    }

    private func formatPreviewList(_ items: [String]) -> String {
        if items.count <= 3 {
            return items.joined(separator: "\n")
        }
        let preview = items.prefix(3).joined(separator: "\n")
        return "\(preview)\n\(l10n.andMore(items.count - 3))"
    }
}

/// Isolated leaf view so 80 ms mic metering updates never invalidate ContentView or TranscribeApp.
private struct MicLevelBar: View {
    @ObservedObject var meter: MicLevelModel
    let label: String

    var body: some View {
        ProgressView(value: Double(meter.level), total: 1.0)
            .progressViewStyle(.linear)
            .frame(maxWidth: 160)
            .accessibilityLabel(label)
    }
}

/// Isolated leaf view so streaming Apple Speech updates never invalidate ContentView or TranscribeApp.
private struct NativeLivePreviewView: View {
    @ObservedObject var preview: LivePreviewModel

    var body: some View {
        if !preview.text.isEmpty {
            ScrollView {
                Text(preview.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 420, maxHeight: 96)
            .padding(.horizontal, 20)
        }
    }
}

/// Separate floating summary mini window (`Window(id: "ai-summary")`).
struct SummaryView: View {
    @ObservedObject var vm: ContentViewModel
    @Environment(\.dismissWindow) private var dismissWindow

    private var l10n: L10n { L10n(language: vm.uiLanguage) }

    var body: some View {
        Group {
            if let summary = vm.aiSummary,
               !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    if !vm.aiSummaryTitle.isEmpty {
                        Text(vm.aiSummaryTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    ScrollView {
                        Text(summary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack {
                        Spacer()
                        Button(vm.copied ? l10n.copied : l10n.copy) {
                            vm.copyToPasteboard(summary)
                        }
                        .buttonStyle(.glass)

                        Button(l10n.done) {
                            dismissWindow(id: "ai-summary")
                        }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(16)
            } else {
                ContentUnavailableView(l10n.aiSummaryWindowTitle, systemImage: "text.magnifyingglass")
            }
        }
        .frame(minWidth: 320, idealWidth: 440, minHeight: 160, maxHeight: 420)
    }
}
