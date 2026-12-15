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
        case openFiles([URL])
        case openPanel
        case voiceRecord
    }

    private var hotKeyManager: GlobalHotKeyManager?
    private var appearanceObservation: NSKeyValueObservation?
    private var pendingTrigger: PendingTrigger?

    var onRequestShowWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        updateAdaptiveAppIcon()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in
                self.updateAdaptiveAppIcon()
            }
        }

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
        if let window = NSApp.windows.first(where: { $0.canBecomeKey && !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            onRequestShowWindow?()
        }
    }

    private func updateAdaptiveAppIcon() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let iconName = isDark ? "AppIconDark" : "AppIcon"
        if let url = Bundle.main.url(forResource: iconName, withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
    }

    static func bringMainWindowToFront() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.canBecomeKey && !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.post(name: .appWillTerminate, object: nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        let targetURLs: [URL] = urls.compactMap { url in
            if url.scheme == "transcribe",
               let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let path = components.queryItems?.first(where: { $0.name == "path" })?.value {
                return URL(fileURLWithPath: path)
            }
            return url
        }
        guard !targetURLs.isEmpty else { return }
        pendingTrigger = .openFiles(targetURLs)
        showMainWindow()
        NotificationCenter.default.post(name: .openAudioFileURL, object: targetURLs)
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
            pendingTrigger = .openFiles(urls)
            showMainWindow()
            NotificationCenter.default.post(name: .openAudioFileURL, object: urls)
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
    @StateObject private var service = TranscriptionService()
    @StateObject private var recorder = AudioRecorder()
    @StateObject private var vocabulary = VocabularyStore()
    @StateObject private var history = HistoryStore()
    @StateObject private var vm = ContentViewModel()
    @ObservedObject private var haptics = HapticEngine.shared

    var body: some Scene {
        let l10n = L10n(language: vm.uiLanguage)

        Window("Transcribe", id: "main") {
            ContentView(
                service: service,
                recorder: recorder,
                vocabulary: vocabulary,
                history: history,
                vm: vm,
                appDelegate: appDelegate
            )
            .frame(minWidth: 440, idealWidth: 540, minHeight: 320, idealHeight: 380)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 540, height: 380)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(l10n.openFile) {
                    openWindow(id: "main")
                    AppDelegate.bringMainWindowToFront()
                    vm.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(recorder.isRecording)

                Button(l10n.recordVoice) {
                    openWindow(id: "main")
                    AppDelegate.bringMainWindowToFront()
                    NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(vm.isProcessing)

                Button(l10n.newFile) {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.reset()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!vm.hasResult)

                Divider()

                Button(l10n.saveResult) {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.saveResultToFile()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty)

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
                .disabled(recorder.isRecording)

                Button(l10n.copyTranscription) {
                    vm.commitEdits(to: vocabulary, history: history)
                    vm.copyCurrentResult()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!vm.hasResult || vm.isResultEmpty)

                Divider()

                Button(l10n.findInText) {
                    vm.isFindPresented = true
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!vm.hasResult || vm.isResultEmpty)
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

                Button(l10n.showHistoryFile) {
                    history.openInFinder()
                }

                Divider()

                Picker(l10n.languageLabel, selection: $vm.language) {
                    ForEach(TranscriptionLanguage.allCases) { lang in
                        Text(lang == .auto ? l10n.autoDetect : lang.menuName).tag(lang)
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

                Toggle(l10n.autoCopyLabel, isOn: $vm.autoCopyEnabled)

                Toggle(l10n.hapticLabel, isOn: $haptics.isEnabled)

                Toggle(l10n.selfLearningLabel, isOn: $vocabulary.isEnabled)

                Button(l10n.openVocabulary) {
                    vocabulary.openInFinder()
                }

                Button(l10n.resetVocabulary) {
                    vocabulary.reset()
                }
                .disabled(vocabulary.termsCount == 0 && vocabulary.replacementsCount == 0)

                Divider()

                Picker(l10n.interfaceLanguageLabel, selection: $vm.uiLanguage) {
                    ForEach(UILanguage.allCases) { lang in
                        Text(lang.displayName(ru: l10n.isRu)).tag(lang)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Button(l10n.cancelTranscription) {
                    vm.clearQueue()
                    service.cancel()
                    vm.reset()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!vm.isProcessing)
            }

            CommandGroup(replacing: .toolbar) {
                Button(l10n.zoomIn) {
                    vm.fontSize = min(28, vm.fontSize + 1)
                    HapticEngine.shared.stepDetent()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button(l10n.zoomOut) {
                    vm.fontSize = max(10, vm.fontSize - 1)
                    HapticEngine.shared.stepDetent()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button(l10n.zoomReset) {
                    vm.fontSize = 13
                    HapticEngine.shared.stepDetent()
                }
                .keyboardShortcut("0", modifiers: .command)
            }
            CommandGroup(replacing: .sidebar) { }
            CommandGroup(replacing: .help) { }
        }

        Settings {
            SettingsView(
                vm: vm,
                vocabulary: vocabulary,
                history: history,
                haptics: haptics
            )
        }

        MenuBarExtra("Transcribe", systemImage: recorder.isRecording ? "waveform.circle.fill" : "waveform") {
            Button(l10n.showWindow) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
            }

            Button(l10n.recordVoice) {
                appDelegate.setPendingTrigger(.voiceRecord)
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
            }
            .disabled(vm.isProcessing)

            Button(l10n.openFile) {
                appDelegate.setPendingTrigger(.openPanel)
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                NotificationCenter.default.post(name: .triggerOpenPanel, object: nil)
            }
            .disabled(recorder.isRecording)

            Button(l10n.showHistory) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                vm.commitEdits(to: vocabulary, history: history)
                vm.isHistoryPresented = true
            }
            .disabled(recorder.isRecording)

            if !history.items.isEmpty {
                Menu(l10n.recentMenu) {
                    ForEach(history.items.prefix(5)) { item in
                        Button {
                            openWindow(id: "main")
                            AppDelegate.bringMainWindowToFront()
                            vm.openHistoryItem(item, vocabulary: vocabulary, history: history)
                        } label: {
                            Text(item.fileName)
                        }
                    }
                }
            }

            Divider()

            Picker(l10n.languageLabel, selection: $vm.language) {
                ForEach(TranscriptionLanguage.allCases) { lang in
                    Text(lang == .auto ? l10n.autoDetect : lang.menuName).tag(lang)
                }
            }

            Picker(l10n.formatLabel, selection: $vm.format) {
                ForEach(TranscriptionFormat.allCases) { fmt in
                    Text(fmt.displayName).tag(fmt)
                }
            }

            Divider()

            Button(l10n.quitApp) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}
