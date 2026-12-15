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
    private static let allowedExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aiff", "aif", "aifc", "ogg", "oga", "opus",
        "flac", "aac", "wma", "caf", "amr", "alac", "mp2", "mka",
        "mp4", "mov", "mkv", "webm", "avi", "m4v", "ts", "mts", "m2ts",
        "mpg", "mpeg", "3gp", "3g2", "flv", "wmv", "ogv"
    ]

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
    @Published var resultText: String = ""
    @Published var resultFormat: TranscriptionFormat = .txt
    @Published var currentFileURL: URL?
    @Published var currentHistoryID: UUID?
    @Published var batchResults: [BatchResultItem] = []
    @Published var selectedBatchItemID: UUID?
    @Published var isDropTargeted = false
    @Published var isHistoryPresented = false
    @Published var isFileImporterPresented = false
    @Published var isFileExporterPresented = false
    @Published var isFindPresented = false
    @Published var copied = false
    @Published var errorMessage: String?
    @Published var queueCurrent: Int = 0
    @Published var queueTotal: Int = 0

    private var originalResultText: String = ""
    private var copiedResetTask: Task<Void, Never>?
    private var pendingQueue: [QueuedFile] = []
    private var isQueueRunning = false
    var onOpenFiles: (([URL]) -> Void)?

    init() {
        let savedUI = UserDefaults.standard.string(forKey: "uiLanguage") ?? UILanguage.system.rawValue
        self.uiLanguage = UILanguage(rawValue: savedUI) ?? .system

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
    }

    var isProcessing: Bool {
        if case .processing = state { return true }
        return false
    }

    var hasResult: Bool {
        if case .result = state { return true }
        return false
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
        sourceURL: URL?
    ) {
        batchResults = []
        selectedBatchItemID = nil
        originalResultText = text
        resultText = text
        resultFormat = format
        currentHistoryID = historyID
        currentFileURL = sourceURL
        state = .result(fileName: fileName)
    }

    func setBatchResults(_ items: [BatchResultItem], title: String) {
        guard !items.isEmpty else { return }
        if items.count == 1, let only = items.first {
            setResult(
                text: only.text,
                fileName: only.fileName,
                format: only.format,
                historyID: only.historyID,
                sourceURL: only.sourceURL
            )
            return
        }
        batchResults = items
        selectedBatchItemID = nil
        let combined = Self.combineBatch(items)
        originalResultText = combined
        resultText = combined
        resultFormat = items.first?.format ?? .txt
        currentHistoryID = nil
        currentFileURL = nil
        state = .result(fileName: title)
    }

    func selectBatchItem(
        _ id: UUID?,
        batchTitle: String,
        vocabulary: VocabularyStore,
        history: HistoryStore
    ) {
        guard batchResults.count > 1 else { return }
        commitEdits(to: vocabulary, history: history)
        selectedBatchItemID = id
        if let id, let item = batchResults.first(where: { $0.id == id }) {
            originalResultText = item.text
            resultText = item.text
            resultFormat = item.format
            currentHistoryID = item.historyID
            currentFileURL = item.sourceURL
            state = .result(fileName: item.fileName)
        } else {
            let combined = Self.combineBatch(batchResults)
            originalResultText = combined
            resultText = combined
            resultFormat = batchResults.first?.format ?? .txt
            currentHistoryID = nil
            currentFileURL = nil
            state = .result(fileName: batchTitle)
        }
    }

    static func combineBatch(_ items: [BatchResultItem]) -> String {
        items.compactMap { item -> String? in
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
        commitEdits(to: vocabulary, history: history)
        copied = false
        setResult(
            text: item.text,
            fileName: item.fileName,
            format: item.format,
            historyID: item.id,
            sourceURL: item.sourceURL
        )
    }

    func commitEdits(to vocabulary: VocabularyStore, history: HistoryStore) {
        guard hasResult, !originalResultText.isEmpty, resultText != originalResultText else { return }
        if selectedBatchItemID != nil || batchResults.isEmpty {
            vocabulary.learn(original: originalResultText, edited: resultText)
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

    func enqueue(_ files: [QueuedFile]) -> Bool {
        guard !files.isEmpty else { return false }
        pendingQueue.append(contentsOf: files)
        if isQueueRunning {
            queueTotal += files.count
            return false
        } else {
            isQueueRunning = true
            queueCurrent = 0
            queueTotal = pendingQueue.count
            return true
        }
    }

    func nextQueuedFile() -> QueuedFile? {
        guard !pendingQueue.isEmpty else { return nil }
        queueCurrent += 1
        return pendingQueue.removeFirst()
    }

    func finishQueue() {
        isQueueRunning = false
        queueCurrent = 0
        queueTotal = 0
    }

    func clearQueue() {
        for item in pendingQueue where item.cleanupAfter {
            try? FileManager.default.removeItem(at: item.url)
        }
        pendingQueue.removeAll()
        isQueueRunning = false
        queueCurrent = 0
        queueTotal = 0
    }

    func reset() {
        copiedResetTask?.cancel()
        copied = false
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
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var service: TranscriptionService
    @ObservedObject var recorder: AudioRecorder
    @ObservedObject var vocabulary: VocabularyStore
    @ObservedObject var history: HistoryStore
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

                    Divider()
                }

                Button(l10n.saveResult, systemImage: "square.and.arrow.down") {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.saveResultToFile()
                }
                .disabled(vm.isResultEmpty)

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

                    if !vm.isResultEmpty {
                        ShareLink(item: vm.resultText) {
                            Label(l10n.shareHelp, systemImage: "square.and.arrow.up")
                        }
                        .help(l10n.shareHelp)
                    }

                    Button {
                        vm.commitEdits(to: vocabulary, history: history)
                        vm.saveResultToFile()
                    } label: {
                        Label(l10n.saveResult, systemImage: "square.and.arrow.down")
                    }
                    .help(l10n.saveHelp)
                    .disabled(vm.isResultEmpty)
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
                }
            )
            .inspectorColumnWidth(min: 230, ideal: 270, max: 360)
        }
        .fileImporter(
            isPresented: $vm.isFileImporterPresented,
            allowedContentTypes: [.audio, .movie, .mpeg4Audio, .mpeg4Movie, .mp3, .wav, .aiff],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                enqueueURLs(urls)
            case .failure(let error):
                HapticEngine.shared.error()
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
                vm.errorMessage = error.localizedDescription
            }
        }
        .dropDestination(for: DroppedMediaFile.self) { droppedItems, _ in
            guard !recorder.isRecording else { return false }
            var accepted: [QueuedFile] = []
            for item in droppedItems {
                if MediaFileFilter.isSupported(item.url) {
                    accepted.append(
                        QueuedFile(
                            url: item.url,
                            displayName: item.displayName,
                            cleanupAfter: item.cleanupAfter
                        )
                    )
                } else if item.cleanupAfter {
                    try? FileManager.default.removeItem(at: item.url)
                }
            }
            guard !accepted.isEmpty else { return false }
            HapticEngine.shared.dropAccepted()
            enqueueAndStart(accepted)
            return true
        } isTargeted: { targeted in
            vm.isDropTargeted = targeted
            if targeted && !recorder.isRecording {
                HapticEngine.shared.dropHoverEnter()
            }
        }
        .onChange(of: vm.isHistoryPresented) { _, presented in
            if presented {
                vm.commitEdits(to: vocabulary, history: history)
            }
        }
        .onChange(of: vm.language) { _, _ in
            HapticEngine.shared.stepDetent()
        }
        .onChange(of: vm.format) { _, _ in
            HapticEngine.shared.stepDetent()
        }
        .onAppear {
            appDelegate.onRequestShowWindow = {
                openWindow(id: "main")
            }
            vm.onOpenFiles = { urls in
                enqueueURLs(urls)
            }
            if let pending = appDelegate.consumePendingTrigger() {
                switch pending {
                case .openFiles(let urls):
                    if !recorder.isRecording {
                        enqueueURLs(urls)
                    }
                case .openPanel:
                    if !recorder.isRecording {
                        vm.presentOpenPanel()
                    }
                case .voiceRecord:
                    toggleVoiceRecording()
                }
            }
        }
        .alert(l10n.errorTitle, isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button(l10n.ok, role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .onDisappear {
            vm.commitEdits(to: vocabulary, history: history)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAudioFileURL)) { note in
            guard !recorder.isRecording else { return }
            _ = appDelegate.consumePendingTrigger()
            if let urls = note.object as? [URL], !urls.isEmpty {
                enqueueURLs(urls)
            } else if let url = note.object as? URL {
                enqueueURLs([url])
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerOpenPanel)) { _ in
            if !recorder.isRecording {
                _ = appDelegate.consumePendingTrigger()
                vm.presentOpenPanel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerVoiceRecord)) { _ in
            _ = appDelegate.consumePendingTrigger()
            toggleVoiceRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillTerminate)) { _ in
            recorder.cancelRecording()
            vm.commitEdits(to: vocabulary, history: history)
            service.shutdown()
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
            Label(l10n.dropPrompt, systemImage: "waveform")
                .symbolEffect(.bounce, value: vm.isDropTargeted)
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
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(vm.isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
    }

    // MARK: - State 1.5: Voice Recording

    private var recordingView: some View {
        let startedAt = recorder.recordingStartedAt ?? Date()
        return ContentUnavailableView {
            Label {
                Text(l10n.recordingNow)
            } icon: {
                Image(systemName: "record.circle")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating)
            }
        } description: {
            Text(startedAt, style: .timer)
                .monospacedDigit()
        } actions: {
            GlassEffectContainer {
                HStack(spacing: 10) {
                    Button(l10n.cancel) {
                        recorder.cancelRecording()
                        HapticEngine.shared.cancelled()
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleVoiceRecording() {
        guard !vm.isProcessing else { return }
        if recorder.isRecording {
            finishVoiceRecording()
        } else {
            Task {
                do {
                    try await recorder.startRecording()
                    HapticEngine.shared.recordStart()
                } catch {
                    HapticEngine.shared.error()
                    vm.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func finishVoiceRecording() {
        guard let url = recorder.stopRecording() else { return }
        HapticEngine.shared.recordStop()
        let title = l10n.isRu ? "Голосовая запись" : "Voice Recording"
        enqueueAndStart([QueuedFile(url: url, displayName: title, cleanupAfter: true)])
    }

    // MARK: - State 2: Progress

    private func processingView(fileName: String, startedAt: Date) -> some View {
        ContentUnavailableView {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)

                Text(fileName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } description: {
            VStack(spacing: 8) {
                if vm.queueTotal > 1 {
                    Text(l10n.queueProgress(current: vm.queueCurrent, total: vm.queueTotal))
                        .monospacedDigit()

                    ProgressView(
                        value: Double(max(0, vm.queueCurrent - 1)),
                        total: Double(vm.queueTotal)
                    )
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 200)
                }

                HStack(spacing: 6) {
                    Text(localizedStatus)
                    Text(startedAt, style: .timer)
                        .monospacedDigit()
                }
            }
        } actions: {
            Button(l10n.cancel) {
                vm.clearQueue()
                service.cancel()
                vm.reset()
                HapticEngine.shared.cancelled()
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var localizedStatus: String {
        switch service.statusLine {
        case "loading": return l10n.loadingModel
        case "warming": return l10n.warmingUpModel
        default: return l10n.transcribing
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
        } else {
            TextEditor(text: $vm.resultText)
                .font(vm.resultFormat == .srt
                      ? .system(size: vm.fontSize, design: .monospaced)
                      : .system(size: vm.fontSize))
                .lineSpacing(4)
                .contentMargins(14)
                .scrollEdgeEffectStyle(.soft, for: .all)
                .findNavigator(isPresented: $vm.isFindPresented)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Transcription Queue

    private func enqueueURLs(_ urls: [URL]) {
        let items = urls
            .filter { MediaFileFilter.isSupported($0) }
            .map { QueuedFile(url: $0, displayName: $0.lastPathComponent, cleanupAfter: false) }
        enqueueAndStart(items)
    }

    private func enqueueAndStart(_ items: [QueuedFile]) {
        guard !items.isEmpty else { return }
        let shouldStartLoop = vm.enqueue(items)
        guard shouldStartLoop else { return }

        vm.commitEdits(to: vocabulary, history: history)
        vm.copied = false

        Task {
            await processQueue()
        }
    }

    private func processQueue() async {
        var completedItems: [BatchResultItem] = []
        var errors: [String] = []
        var wasCancelled = false

        while let item = vm.nextQueuedFile() {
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
                let rawText = try await service.transcribe(
                    fileURL: item.url,
                    format: selectedFormat,
                    language: selectedLang
                )
                let cleaned = selectedFormat == .txt
                    ? vocabulary.processTranscription(rawText, language: selectedLang)
                    : rawText

                let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                let historyID: UUID? = trimmed.isEmpty ? nil : history.add(
                    fileName: item.displayName,
                    sourceURL: persistedSourceURL,
                    text: cleaned,
                    format: selectedFormat,
                    language: selectedLang
                ).id

                completedItems.append(
                    BatchResultItem(
                        id: UUID(),
                        fileName: item.displayName,
                        text: cleaned,
                        format: selectedFormat,
                        historyID: historyID,
                        sourceURL: persistedSourceURL
                    )
                )
            } catch TranscriptionError.cancelled {
                wasCancelled = true
                vm.clearQueue()
                break
            } catch {
                errors.append("\(item.displayName): \(error.localizedDescription)")
            }
        }

        vm.finishQueue()

        if wasCancelled {
            vm.currentFileURL = nil
            vm.state = .idle
            return
        }

        if !completedItems.isEmpty {
            vm.setBatchResults(completedItems, title: l10n.filesCountTitle(completedItems.count))
            if vm.autoCopyEnabled && !vm.isResultEmpty {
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
            if errors.count <= 3 {
                vm.errorMessage = errors.joined(separator: "\n")
            } else {
                let preview = errors.prefix(3).joined(separator: "\n")
                let more = errors.count - 3
                let suffix = l10n.isRu ? "…и ещё \(more)" : "…and \(more) more"
                vm.errorMessage = "\(preview)\n\(suffix)"
            }
        }
    }
}
