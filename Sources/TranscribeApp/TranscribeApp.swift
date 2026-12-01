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
    private var hotKeyManager: GlobalHotKeyManager?
    private var appearanceObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        updateAdaptiveAppIcon()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in
                self.updateAdaptiveAppIcon()
            }
        }

        hotKeyManager = GlobalHotKeyManager {
            HapticEngine.shared.summon()
            Self.bringMainWindowToFront()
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
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeKey && !($0 is NSPanel) }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.post(name: .appWillTerminate, object: nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        Self.bringMainWindowToFront()
        if first.scheme == "transcribe",
           let components = URLComponents(url: first, resolvingAgainstBaseURL: false),
           let path = components.queryItems?.first(where: { $0.name == "path" })?.value {
            let fileURL = URL(fileURLWithPath: path)
            NotificationCenter.default.post(name: .openAudioFileURL, object: fileURL)
            return
        }
        NotificationCenter.default.post(name: .openAudioFileURL, object: first)
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let isRu = (Locale.preferredLanguages.first ?? "en").hasPrefix("ru")
        let openItem = NSMenuItem(
            title: isRu ? "Открыть файл…" : "Open File…",
            action: #selector(dockOpenFile),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let recItem = NSMenuItem(
            title: isRu ? "Записать голос" : "Record Voice",
            action: #selector(dockRecordVoice),
            keyEquivalent: ""
        )
        recItem.target = self
        menu.addItem(recItem)
        return menu
    }

    @objc private func dockOpenFile() {
        Self.bringMainWindowToFront()
        NotificationCenter.default.post(name: .triggerOpenPanel, object: nil)
    }

    @objc private func dockRecordVoice() {
        Self.bringMainWindowToFront()
        NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
    }

    @objc func transcribeFileService(
        _ pboard: NSPasteboard,
        userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first {
            Self.bringMainWindowToFront()
            NotificationCenter.default.post(name: .openAudioFileURL, object: first)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            Self.bringMainWindowToFront()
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
    @StateObject private var vm = ContentViewModel()
    @ObservedObject private var haptics = HapticEngine.shared

    var body: some Scene {
        let l10n = L10n(language: vm.uiLanguage)

        Window("Transcribe", id: "main") {
            ContentView(service: service, recorder: recorder, vocabulary: vocabulary, vm: vm)
                .frame(minWidth: 380, idealWidth: 440, minHeight: 300, idealHeight: 360)
        }
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 440, height: 360)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(l10n.openFile) {
                    vm.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(vm.isProcessing || recorder.isRecording)

                Button(l10n.recordVoice) {
                    NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(vm.isProcessing)

                Button(l10n.newFile) {
                    vm.commitEdits(to: vocabulary)
                    vm.reset()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!vm.hasResult)

                Divider()

                Button(l10n.saveResult) {
                    vm.commitEdits(to: vocabulary)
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
                    vm.pasteFileFromClipboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(vm.isProcessing || recorder.isRecording)

                Button(l10n.copyTranscription) {
                    vm.commitEdits(to: vocabulary)
                    vm.copyCurrentResult()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!vm.hasResult || vm.isResultEmpty)
            }

            CommandMenu(l10n.transcriptionMenu) {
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

        MenuBarExtra("Transcribe", systemImage: recorder.isRecording ? "waveform.circle.fill" : "waveform") {
            Button(l10n.showWindow) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
            }

            Button(l10n.recordVoice) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                NotificationCenter.default.post(name: .triggerVoiceRecord, object: nil)
            }
            .disabled(vm.isProcessing)

            Button(l10n.openFile) {
                openWindow(id: "main")
                AppDelegate.bringMainWindowToFront()
                NotificationCenter.default.post(name: .triggerOpenPanel, object: nil)
            }
            .disabled(vm.isProcessing || recorder.isRecording)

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

            Text("⌘+T+R  /  ⌥⇧T")
                .foregroundStyle(.secondary)

            Divider()

            Button(l10n.quitApp) {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}
