import SwiftUI
import AppKit

extension Notification.Name {
    static let openAudioFileURL = Notification.Name("com.local.TranscribeApp.openAudioFileURL")
    static let triggerOpenPanel = Notification.Name("com.local.TranscribeApp.triggerOpenPanel")
    static let triggerVoiceRecord = Notification.Name("com.local.TranscribeApp.triggerVoiceRecord")
    static let appWillTerminate = Notification.Name("com.local.TranscribeApp.appWillTerminate")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    enum PendingTrigger {
        case openFiles([URL], requiresConfirmation: Bool)
        case openPanel
        case voiceRecord
    }

    private var hotKeyManager: GlobalHotKeyManager?
    private var pendingTrigger: PendingTrigger?

    var onRequestShowWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        NSApp.servicesProvider = self

        hotKeyManager = GlobalHotKeyManager { [weak self] in
            HapticEngine.shared.summon()
            self?.showMainWindow()
        }
    }

    func consumePendingTrigger() -> PendingTrigger? {
        defer { pendingTrigger = nil }
        return pendingTrigger
    }

    func setPendingTrigger(_ trigger: PendingTrigger) {
        pendingTrigger = trigger
    }

    func showMainWindow() {
        NSApp.activate()
        if let window = Self.findMainWindow() {
            window.makeKeyAndOrderFront(nil)
        } else {
            onRequestShowWindow?()
        }
    }

    static func bringMainWindowToFront() {
        NSApp.activate()
        if let window = findMainWindow() {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private static func findMainWindow() -> NSWindow? {
        NSApp.windows.first { win in
            guard win.canBecomeKey, !(win is NSPanel) else { return false }
            let id = win.identifier?.rawValue ?? ""
            if id.contains("ai-summary") || id.contains("com_apple_SwiftUI_Settings") {
                return false
            }
            return id == "main" || id.hasPrefix("main-") || win.title == "Transcribe"
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.post(name: .appWillTerminate, object: nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        var requiresConfirmation = false
        let targetURLs: [URL] = urls.compactMap { url in
            if url.scheme == "transcribe",
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let path = components.queryItems?.first(where: { $0.name == "path" })?.value {
                requiresConfirmation = true
                return URL(fileURLWithPath: path)
            }
            return url
        }
        guard !targetURLs.isEmpty else { return }
        pendingTrigger = .openFiles(targetURLs, requiresConfirmation: requiresConfirmation)
        showMainWindow()
        NotificationCenter.default.post(
            name: .openAudioFileURL,
            object: targetURLs,
            userInfo: ["requiresConfirmation": requiresConfirmation]
        )
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let savedUI = UserDefaults.standard.string(forKey: "uiLanguage") ?? UILanguage.system.rawValue
        let l10n = L10n(language: UILanguage(rawValue: savedUI) ?? .system)

        let openItem = NSMenuItem(
            title: l10n.openFile,
            action: #selector(dockOpenFile),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let recItem = NSMenuItem(
            title: l10n.recordVoice,
            action: #selector(dockRecordVoice),
            keyEquivalent: ""
        )
        recItem.target = self
        menu.addItem(recItem)
        return menu
    }

    @objc private func dockOpenFile() {
        pendingTrigger = .openPanel
        showMainWindow()
        NotificationCenter.default.post(name: .triggerOpenPanel, object: nil)
    }

    @objc private func dockRecordVoice() {
        pendingTrigger = .voiceRecord
        showMainWindow()
        NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
    }

    @objc func transcribeFileService(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            pendingTrigger = .openFiles(urls, requiresConfirmation: false)
            showMainWindow()
            NotificationCenter.default.post(name: .openAudioFileURL, object: urls)
        } else {
            let savedUI = UserDefaults.standard.string(forKey: "uiLanguage") ?? UILanguage.system.rawValue
            let isRu = (UILanguage(rawValue: savedUI) ?? .system).isRussian
            error.pointee = (isRu ? "Не найдены аудио- или видеофайлы." : "No supported audio or video files found.") as NSString
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct TranscribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @StateObject private var service = TranscriptionService()
    @StateObject private var nativeSpeech = NativeSpeechService()
    @StateObject private var recorder = AudioRecorder()
    @StateObject private var vocabulary = VocabularyStore()
    @StateObject private var history = HistoryStore()
    @StateObject private var ai = AIManager()
    @StateObject private var modelManager = ModelManager()
    @StateObject private var vm = ContentViewModel()
    @ObservedObject private var haptics = HapticEngine.shared

    var body: some Scene {
        let l10n = L10n(language: vm.uiLanguage)

        Window("Transcribe", id: "main") {
            ContentView(
                service: service,
                nativeSpeech: nativeSpeech,
                recorder: recorder,
                vocabulary: vocabulary,
                history: history,
                ai: ai,
                modelManager: modelManager,
                vm: vm,
                appDelegate: appDelegate
            )
            .frame(minWidth: 440, idealWidth: 540, minHeight: 320, idealHeight: 380)
        }
        .windowToolbarStyle(.unified)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 540, height: 380)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(l10n.openFile) {
                    openWindow(id: "main")
                    AppDelegate.bringMainWindowToFront()
                    vm.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(recorder.isRecording || vm.isAIPolishing)

                Button(l10n.recordVoice) {
                    openWindow(id: "main")
                    AppDelegate.bringMainWindowToFront()
                    NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(vm.isProcessing || vm.isAIPolishing)

                Button(l10n.newFile) {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.reset()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!vm.hasResult || vm.isAIPolishing)
            }

            CommandGroup(replacing: .saveItem) {
                Button(l10n.saveResult) {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.saveResultToFile()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty || vm.isAIPolishing)

                Button(l10n.revealInFinder) {
                    vm.revealCurrentFileInFinder()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(vm.currentFileURL == nil)
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Button(l10n.pasteFile) {
                    openWindow(id: "main")
                    AppDelegate.bringMainWindowToFront()
                    vm.pasteFileFromClipboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(recorder.isRecording || vm.isAIPolishing)

                Button(l10n.copyTranscription) {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.copyCurrentResult()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!vm.hasResult || vm.isResultEmpty)
            }

            CommandGroup(after: .textEditing) {
                Divider()
                Button(l10n.findInText) {
                    vm.isFindPresented = true
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty || vm.isCombinedBatchView || vm.isAIPolishing)
            }

            CommandMenu(l10n.transcriptionMenu) {
                Button(l10n.showHistory) {
                    openWindow(id: "main")
                    AppDelegate.bringMainWindowToFront()
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.isHistoryPresented.toggle()
                }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(recorder.isRecording)

                Divider()

                Picker(l10n.engineLabel, selection: $vm.engine) {
                    ForEach(TranscriptionEngine.allCases) { eng in
                        Text(eng.displayName(isRu: l10n.isRu)).tag(eng)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Picker(l10n.languageLabel, selection: $vm.language) {
                    ForEach(TranscriptionLanguage.allCases) { lang in
                        Text(lang.menuName(isRu: l10n.isRu)).tag(lang)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Picker(l10n.formatLabel, selection: $vm.format) {
                    ForEach(TranscriptionFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                if ai.config.isEnabled {
                    Button(l10n.aiPolishButton, systemImage: "sparkles") {
                        Task { await vm.polishCurrentResult(using: ai, vocabulary: vocabulary, history: history) }
                    }
                    .disabled(!vm.canPolishWithAI || !ai.isConfiguredForUI)

                    Divider()
                }

                Button(l10n.cancelTranscription) {
                    if recorder.isRecording {
                        recorder.cancelRecording()
                    } else if vm.isAIPolishing {
                        ai.cancelPolish()
                    } else {
                        vm.clearQueue()
                        service.cancel()
                        nativeSpeech.cancel()
                        vm.reset()
                    }
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!vm.isProcessing && !recorder.isRecording && !vm.isAIPolishing)
            }

            CommandGroup(after: .toolbar) {
                Divider()
                Button(l10n.zoomIn) {
                    vm.fontSize = min(28, vm.fontSize + 1)
                    HapticEngine.shared.stepDetent()
                }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty)

                Button(l10n.zoomOut) {
                    vm.fontSize = max(10, vm.fontSize - 1)
                    HapticEngine.shared.stepDetent()
                }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty)

                Button(l10n.zoomReset) {
                    vm.fontSize = 13
                    HapticEngine.shared.stepDetent()
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty)
            }
        }

        Window(l10n.aiSummaryWindowTitle, id: "ai-summary") {
            SummaryView(vm: vm)
        }
        .windowLevel(.floating)
        .windowManagerRole(.associated)
        .windowResizability(.contentMinSize)
        .defaultWindowPlacement { content, context in
            let size = content.sizeThatFits(.unspecified)
            let visible = context.defaultDisplay.visibleRect
            let origin = CGPoint(x: visible.maxX - size.width - 28, y: visible.minY + 48)
            return WindowPlacement(origin, size: size)
        }

        Settings {
            SettingsView(
                vm: vm,
                service: service,
                modelManager: modelManager,
                vocabulary: vocabulary,
                history: history,
                haptics: haptics,
                ai: ai
            )
        }

        MenuBarExtra("Transcribe", systemImage: recorder.isRecording ? "waveform.circle.fill" : "waveform") {
            Button(l10n.showWindow) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
            }

            Button(recorder.isRecording ? l10n.stopRecording : l10n.recordVoice) {
                appDelegate.setPendingTrigger(.voiceRecord)
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
            }
            .disabled(vm.isProcessing || vm.isAIPolishing)

            Button(l10n.openFile) {
                appDelegate.setPendingTrigger(.openPanel)
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                NotificationCenter.default.post(name: .triggerOpenPanel, object: nil)
            }
            .disabled(recorder.isRecording || vm.isAIPolishing)

            Button(l10n.showHistory) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                vm.commitEdits(to: vocabulary, history: history)
                vm.isHistoryPresented = true
            }
            .disabled(recorder.isRecording)

            if !history.rows.isEmpty {
                Menu(l10n.recentMenu) {
                    ForEach(history.rows.prefix(5)) { row in
                        Button {
                            openWindow(id: "main")
                            AppDelegate.bringMainWindowToFront()
                            if let item = history.item(id: row.id) {
                                vm.openHistoryItem(item, vocabulary: vocabulary, history: history)
                            }
                        } label: {
                            Text(row.fileName)
                        }
                        .disabled(recorder.isRecording || vm.isAIPolishing)
                    }
                }
                .disabled(recorder.isRecording || vm.isAIPolishing)
            }

            Divider()

            Picker(l10n.languageLabel, selection: $vm.language) {
                ForEach(TranscriptionLanguage.allCases) { lang in
                    Text(lang.menuName(isRu: l10n.isRu)).tag(lang)
                }
            }

            Picker(l10n.formatLabel, selection: $vm.format) {
                ForEach(TranscriptionFormat.allCases) { fmt in
                    Text(fmt.displayName).tag(fmt)
                }
            }

            Divider()

            Button(l10n.settingsMenu) {
                NSApp.activate()
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)

            Button(l10n.quitApp) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}
