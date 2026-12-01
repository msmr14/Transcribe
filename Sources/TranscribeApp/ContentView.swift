import SwiftUI
import UniformTypeIdentifiers
import AppKit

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
    @Published var currentFileURL: URL?
    @Published var isDropTargeted = false
    @Published var copied = false
    @Published var errorMessage: String?

    private var originalResultText: String = ""
    var onOpenFile: ((URL) -> Void)?

    init() {
        let savedUI = UserDefaults.standard.string(forKey: "uiLanguage") ?? UILanguage.system.rawValue
        self.uiLanguage = UILanguage(rawValue: savedUI) ?? .system
        self.language = .auto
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

    func setResult(text: String, fileName: String) {
        originalResultText = text
        resultText = text
        state = .result(fileName: fileName)
    }

    func commitEdits(to vocabulary: VocabularyStore) {
        guard hasResult, !originalResultText.isEmpty, resultText != originalResultText else { return }
        vocabulary.learn(original: originalResultText, edited: resultText)
        originalResultText = resultText
    }

    func reset() {
        copied = false
        resultText = ""
        originalResultText = ""
        currentFileURL = nil
        NSApp.keyWindow?.representedURL = nil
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
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first {
            onOpenFile?(first)
        }
    }

    func copyToPasteboard(_ text: String, silent: Bool = false) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if !silent {
            HapticEngine.shared.copied()
        }
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copied = false
        }
    }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .mpeg4Audio, .mp3, .wav, .aiff]
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { [weak self] response in
                if response == .OK, let url = panel.url {
                    DispatchQueue.main.async {
                        self?.onOpenFile?(url)
                    }
                }
            }
        } else {
            panel.begin { [weak self] response in
                if response == .OK, let url = panel.url {
                    DispatchQueue.main.async {
                        self?.onOpenFile?(url)
                    }
                }
            }
        }
    }

    func saveResultToFile() {
        guard case .result(let fileName) = state, !isResultEmpty else { return }
        let baseName = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let ext = format.rawValue

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(baseName).\(ext)"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try resultText.write(to: url, atomically: true, encoding: .utf8)
                HapticEngine.shared.saved()
            } catch {
                HapticEngine.shared.error()
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct ContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var service: TranscriptionService
    @ObservedObject var recorder: AudioRecorder
    @ObservedObject var vocabulary: VocabularyStore
    @ObservedObject var vm: ContentViewModel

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
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(toolbarTitle)
        .onDrop(of: [.fileURL, .mpeg4Audio, .audio, .movie, .item], isTargeted: $vm.isDropTargeted) { providers in
            guard !vm.isProcessing else { return false }
            let accepted = handleDrop(providers: providers)
            if accepted {
                HapticEngine.shared.dropAccepted()
            }
            return accepted
        }
        .onChange(of: vm.isDropTargeted) { _, targeted in
            if targeted && !vm.isProcessing {
                HapticEngine.shared.dropHoverEnter()
            }
        }
        .sensoryFeedback(.levelChange, trigger: vm.isDropTargeted) { _, targeted in
            targeted && !vm.isProcessing && HapticEngine.shared.isEnabled
        }
        .sensoryFeedback(.alignment, trigger: vm.copied) { _, isCopied in
            isCopied && HapticEngine.shared.isEnabled
        }
        .sensoryFeedback(.levelChange, trigger: recorder.isRecording) { _, _ in
            HapticEngine.shared.isEnabled
        }
        .sensoryFeedback(.levelChange, trigger: vm.fontSize) { _, _ in
            HapticEngine.shared.isEnabled
        }
        .onChange(of: vm.language) { _, _ in
            HapticEngine.shared.stepDetent()
        }
        .onChange(of: vm.format) { _, _ in
            HapticEngine.shared.stepDetent()
        }
        .onAppear {
            vm.onOpenFile = { url in
                startTranscription(for: url, displayName: url.lastPathComponent, cleanupAfter: false)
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
            vm.commitEdits(to: vocabulary)
            service.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAudioFileURL)) { note in
            if let url = note.object as? URL, !vm.isProcessing {
                startTranscription(for: url, displayName: url.lastPathComponent, cleanupAfter: false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerOpenPanel)) { _ in
            if !vm.isProcessing && !recorder.isRecording {
                vm.presentOpenPanel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .triggerVoiceRecord)) { _ in
            toggleVoiceRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillTerminate)) { _ in
            recorder.cancelRecording()
            vm.commitEdits(to: vocabulary)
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

    // MARK: - State 1: Idle / Drop Zone

    private var idleView: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(vm.isDropTargeted ? Color.accentColor : .secondary)

            Text(l10n.dropPrompt)
                .font(.headline)
                .foregroundStyle(.primary)

            HStack(spacing: 10) {
                Button(l10n.chooseFile) {
                    vm.presentOpenPanel()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .hapticHover()

                Button {
                    toggleVoiceRecording()
                } label: {
                    Image(systemName: "mic.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .hapticHover()
                .help("\(l10n.recordVoice) (⌘R)")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(vm.isDropTargeted ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    vm.isDropTargeted ? Color.accentColor : Color.primary.opacity(0.12),
                    style: StrokeStyle(lineWidth: 1.25, dash: [5, 4])
                )
        )
    }

    // MARK: - State 1.5: Voice Recording

    private var recordingView: some View {
        let startedAt = recorder.recordingStartedAt ?? Date()
        return VStack(spacing: 14) {
            Spacer()

            Circle()
                .fill(Color.red)
                .frame(width: 14, height: 14)

            Text(l10n.recordingNow)
                .font(.headline)
                .foregroundStyle(.primary)

            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
                let mins = elapsed / 60
                let secs = elapsed % 60
                Text(String(format: "%d:%02d", mins, secs))
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 10) {
                Button(l10n.cancel) {
                    recorder.cancelRecording()
                    HapticEngine.shared.cancelled()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .hapticHover()
                .keyboardShortcut(.cancelAction)

                Button(l10n.stopRecording) {
                    finishVoiceRecording()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .hapticHover()
                .keyboardShortcut(.defaultAction)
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
        startTranscription(for: url, displayName: title, cleanupAfter: true)
    }

    // MARK: - State 2: Minimal Progress (with Live Streaming)

    private func processingView(fileName: String, startedAt: Date) -> some View {
        let hasLiveText = !service.liveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 12) {
            if hasLiveText {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)

                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
                        let mins = elapsed / 60
                        let secs = elapsed % 60
                        let timeString = String(format: "%d:%02d", mins, secs)
                        Text("\(localizedStatus)  \(timeString)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        Text(service.liveText)
                            .font(.system(size: vm.fontSize))
                            .lineSpacing(4)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .id("liveBottom")
                    }
                    .onChange(of: service.liveText) { _, _ in
                        proxy.scrollTo("liveBottom", anchor: .bottom)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
            } else {
                Spacer()

                ProgressView()
                    .controlSize(.regular)

                Text(fileName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
                    let mins = elapsed / 60
                    let secs = elapsed % 60
                    let timeString = String(format: "%d:%02d", mins, secs)
                    Text("\(localizedStatus)  \(timeString)")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Button(l10n.cancel) {
                service.cancel()
                vm.reset()
                HapticEngine.shared.cancelled()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .hapticHover()
            .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var localizedStatus: String {
        switch service.statusLine {
        case "loading": return l10n.loadingModel
        case "warming": return l10n.warmingUpModel
        case "polishing": return l10n.polishing
        default: return l10n.transcribing
        }
    }

    // MARK: - State 3: Clean Result

    private var resultView: some View {
        let isEmpty = vm.isResultEmpty

        return VStack(spacing: 14) {
            Group {
                if isEmpty {
                    VStack {
                        Spacer()
                        Text(l10n.noSpeechDetected)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $vm.resultText)
                        .font(vm.format == .srt
                              ? .system(size: vm.fontSize, design: .monospaced)
                              : .system(size: vm.fontSize))
                        .lineSpacing(4)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )

            HStack(spacing: 10) {
                Button(l10n.newFile) {
                    vm.commitEdits(to: vocabulary)
                    vm.reset()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .hapticHover()

                Spacer()

                if !isEmpty {
                    ShareLink(item: vm.resultText) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .hapticHover()
                    .help(l10n.shareHelp)
                }

                Button {
                    vm.commitEdits(to: vocabulary)
                    vm.saveResultToFile()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .hapticHover()
                .help(l10n.saveHelp)
                .disabled(isEmpty)

                Button {
                    vm.commitEdits(to: vocabulary)
                    vm.copyToPasteboard(vm.resultText)
                } label: {
                    Label(vm.copied ? l10n.copied : l10n.copy, systemImage: vm.copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .hapticHover()
                .disabled(isEmpty)
                .draggable(vm.resultText)
            }
        }
    }

    // MARK: - Drop & Transcription

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else {
                    return
                }
                DispatchQueue.main.async {
                    startTranscription(for: url, displayName: url.lastPathComponent, cleanupAfter: false)
                }
            }
            return true
        }

        let fallbackTypes: [UTType] = [.mpeg4Audio, .audio, .movie, .item]
        for type in fallbackTypes {
            if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) }) {
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { tempURL, _ in
                    guard let tempURL else { return }
                    let originalName = tempURL.lastPathComponent
                    let destURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString + "_" + originalName)
                    do {
                        try FileManager.default.copyItem(at: tempURL, to: destURL)
                        DispatchQueue.main.async {
                            startTranscription(for: destURL, displayName: originalName, cleanupAfter: true)
                        }
                    } catch {
                        return
                    }
                }
                return true
            }
        }

        return false
    }

    private func startTranscription(for url: URL, displayName: String, cleanupAfter: Bool) {
        vm.commitEdits(to: vocabulary)
        vm.copied = false
        vm.currentFileURL = cleanupAfter ? nil : url
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            vm.state = .processing(fileName: displayName, startedAt: Date())
        }
        NSApp.keyWindow?.representedURL = cleanupAfter ? nil : url
        let selectedLang = vm.language
        let selectedFormat = vm.format
        Task {
            defer {
                if cleanupAfter {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            do {
                let rawText = try await service.transcribe(
                    fileURL: url,
                    format: selectedFormat,
                    language: selectedLang
                )
                let cleaned = selectedFormat == .txt
                    ? vocabulary.processTranscription(rawText, language: selectedLang)
                    : rawText
                vm.setResult(text: cleaned, fileName: displayName)
                if vm.autoCopyEnabled && !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    vm.copyToPasteboard(cleaned, silent: true)
                }
                HapticEngine.shared.transcriptionSuccess()
                if !NSApp.isActive {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            } catch TranscriptionError.cancelled {
                NSApp.keyWindow?.representedURL = nil
                vm.state = .idle
            } catch {
                NSApp.keyWindow?.representedURL = nil
                HapticEngine.shared.error()
                vm.errorMessage = error.localizedDescription
                vm.state = .idle
            }
        }
    }
}
