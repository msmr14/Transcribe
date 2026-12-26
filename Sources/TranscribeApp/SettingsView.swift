import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
private final class SettingsUIState: ObservableObject {
    @Published var showResetVocabConfirm = false
    @Published var diagnosticsCopied = false
}

struct SettingsView: View {
    @ObservedObject var vm: ContentViewModel
    @ObservedObject var service: TranscriptionService
    @ObservedObject var modelManager: ModelManager
    @ObservedObject var vocabulary: VocabularyStore
    @ObservedObject var history: HistoryStore
    @ObservedObject var haptics: HapticEngine
    @ObservedObject var ai: AIManager
    @StateObject private var aiVM: AISettingsViewModel
    @StateObject private var uiState = SettingsUIState()
    @StateObject private var updater = UpdateChecker()

    init(
        vm: ContentViewModel,
        service: TranscriptionService,
        modelManager: ModelManager,
        vocabulary: VocabularyStore,
        history: HistoryStore,
        haptics: HapticEngine,
        ai: AIManager
    ) {
        self.vm = vm
        self.service = service
        self.modelManager = modelManager
        self.vocabulary = vocabulary
        self.history = history
        self.haptics = haptics
        self.ai = ai
        _aiVM = StateObject(wrappedValue: AISettingsViewModel(manager: ai))
    }

    private var l10n: L10n { L10n(language: vm.uiLanguage) }

    var body: some View {
        TabView {
            Tab(l10n.transcriptionMenu, systemImage: "waveform") {
                transcriptionTab
            }
            .help(Text(l10n.transcriptionMenu))

            Tab(l10n.aiSection, systemImage: "sparkles") {
                aiTab
            }
            .help(Text(l10n.aiSection))

            Tab(l10n.generalSection, systemImage: "gearshape") {
                generalTab
            }
            .help(Text(l10n.generalSection))
        }
        .frame(width: 520)
        .frame(minHeight: 260)
        .onAppear {
            aiVM.syncWithManager()
            modelManager.refresh()
        }
        .alert(l10n.resetVocabularyConfirmTitle, isPresented: $uiState.showResetVocabConfirm) {
            Button(l10n.cancel, role: .cancel) {}
            Button(l10n.resetVocabulary, role: .destructive) {
                vocabulary.reset()
            }
        } message: {
            Text(l10n.resetVocabularyConfirmMessage)
        }
    }

    private var savedKeyStatusText: String {
        switch aiVM.savedKeyState {
        case .accessible: return l10n.aiKeySaved
        case .inaccessible: return l10n.aiKeyInaccessible
        case .missing: return l10n.aiKeyNotSaved
        }
    }

    private var savedKeyStatusIcon: String {
        switch aiVM.savedKeyState {
        case .accessible: return "checkmark.circle.fill"
        case .inaccessible: return "exclamationmark.triangle.fill"
        case .missing: return "minus.circle"
        }
    }

    private var baseURLIsValid: Bool {
        (try? AIManager.validatedBaseURL(ai.config.baseURL)) != nil
    }

    private var transcriptionTab: some View {
        Form {
            Section {
                Picker(l10n.engineLabel, selection: $vm.engine) {
                    ForEach(TranscriptionEngine.allCases) { eng in
                        Text(eng.displayName(isRu: l10n.isRu)).tag(eng)
                    }
                }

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

                Toggle(l10n.autoCopyLabel, isOn: $vm.autoCopyEnabled)
            } footer: {
                if vm.engine == .appleSpeech {
                    Text(l10n.appleSpeechNote)
                }
            }

            Section {
                Toggle(l10n.selfLearningLabel, isOn: $vocabulary.isEnabled)

                LabeledContent(l10n.vocabularyLabel) {
                    HStack {
                        Button(l10n.openVocabulary) {
                            vocabulary.openInFinder()
                        }
                        Button(l10n.resetVocabulary, role: .destructive) {
                            uiState.showResetVocabConfirm = true
                        }
                        .disabled(vocabulary.termsCount == 0 && vocabulary.replacementsCount == 0)
                    }
                }
            } header: {
                Text(l10n.selfLearningSection)
            } footer: {
                Text(l10n.vocabularyStats(
                    terms: vocabulary.termsCount,
                    replacements: vocabulary.replacementsCount,
                    fixed: vocabulary.autoFixedCount
                ))
            }
        }
        .formStyle(.grouped)
    }

    private var aiTab: some View {
        Form {
            Section {
                Toggle(l10n.aiEnable, isOn: $ai.config.isEnabled)

                if ai.config.isEnabled {
                    Picker(l10n.aiProvider, selection: $ai.config.provider) {
                        ForEach(AIProvider.allCases) { provider in
                            Text(provider.displayName(isRu: l10n.isRu)).tag(provider)
                        }
                    }
                    .onChange(of: ai.config.provider) { _, newProvider in
                        aiVM.providerChanged(to: newProvider)
                    }

                    if ai.config.provider.isOnDeviceApple {
                        let status = AIManager.appleIntelligenceStatusDescription(isRu: l10n.isRu)
                        LabeledContent("Apple Intelligence") {
                            Label(status.text, systemImage: status.ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(status.ready ? .green : .orange)
                        }

                        Toggle(l10n.aiAutoPolish, isOn: $ai.config.autoPolish)
                    } else {
                        TextField(l10n.aiBaseURL, text: $ai.config.baseURL, prompt: Text("https://api.openai.com/v1"))
                            .font(.system(.body, design: .monospaced))
                            .autocorrectionDisabled(true)

                        if !ai.config.baseURL.isEmpty && !baseURLIsValid {
                            Label(
                                AIError.invalidBaseURL.description(isRu: l10n.isRu),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        }

                        SecureField(
                            ai.config.provider.requiresAPIKey ? l10n.aiAPIKey : l10n.aiAPIKeyOptional,
                            text: $aiVM.apiKeyInput
                        )
                        .onSubmit {
                            aiVM.saveKey(isRu: l10n.isRu)
                        }

                        LabeledContent(l10n.aiKeyStatus) {
                            Label(savedKeyStatusText, systemImage: savedKeyStatusIcon)
                                .foregroundStyle(
                                    aiVM.savedKeyState == .accessible ? .green
                                    : (aiVM.savedKeyState == .inaccessible ? .orange : .secondary)
                                )
                        }

                        HStack {
                            Button(l10n.aiSaveKey) {
                                aiVM.saveKey(isRu: l10n.isRu)
                            }
                            .disabled(!aiVM.canSaveKey)

                            Button(l10n.aiDeleteKey, role: .destructive) {
                                aiVM.removeKey(isRu: l10n.isRu)
                            }
                            .disabled(aiVM.savedKeyState == .missing)

                            Spacer()

                            Button {
                                Task { await aiVM.testConnection(isRu: l10n.isRu) }
                            } label: {
                                if aiVM.isTesting {
                                    ProgressView()
                                        .controlSize(.small)
                                        .accessibilityLabel(l10n.aiTesting)
                                } else {
                                    Text(l10n.aiTestConnection)
                                }
                            }
                            .disabled(aiVM.isTesting || !baseURLIsValid)
                        }

                        if let message = aiVM.testMessage {
                            Label(
                                message,
                                systemImage: aiVM.testSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(aiVM.testSucceeded == true ? .green : .orange)
                        }

                        TextField(l10n.aiModel, text: $ai.config.model)
                            .font(.system(.body, design: .monospaced))
                            .autocorrectionDisabled(true)

                        if !aiVM.availableModels.isEmpty {
                            Picker(l10n.aiModelsFromList, selection: $ai.config.model) {
                                ForEach(aiVM.availableModels, id: \.self) { model in
                                    Text(model).tag(model)
                                }
                            }
                        }

                        if !ai.config.provider.isAnthropic {
                            Picker(l10n.aiReasoningEffort, selection: Binding<String>(
                                get: { ai.config.reasoningEffort ?? "" },
                                set: { ai.config.reasoningEffort = $0.isEmpty ? nil : $0 }
                            )) {
                                Text(l10n.aiEffortDefault).tag("")
                                Text("low").tag("low")
                                Text("medium").tag("medium")
                                Text("high").tag("high")
                                Text("max").tag("max")
                            }
                        }

                        Toggle(l10n.aiAutoPolish, isOn: $ai.config.autoPolish)

                        if ai.isCircuitOpen {
                            HStack {
                                Label(l10n.aiCircuitOpen, systemImage: "pause.circle.fill")
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                                Spacer()
                                Button(l10n.aiResetCircuit) {
                                    ai.resetCircuitBreaker()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            } footer: {
                if ai.config.isEnabled {
                    Text(ai.config.provider.isOnDeviceApple ? l10n.aiOnDeviceNote : l10n.aiPrivacyNote)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var generalTab: some View {
        Form {
            Section {
                Picker(l10n.interfaceLanguageLabel, selection: $vm.uiLanguage) {
                    ForEach(UILanguage.allCases) { lang in
                        Text(lang.displayName(ru: l10n.isRu)).tag(lang)
                    }
                }

                Toggle(l10n.hapticLabel, isOn: $haptics.isEnabled)

                LabeledContent(l10n.globalHotkeyLabel) {
                    Text("⌥⇧T")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                LabeledContent(l10n.historyTitle) {
                    Button(l10n.showHistoryFile) {
                        history.openInFinder()
                    }
                }
            }

            Section(l10n.environmentSection) {
                if let env = modelManager.env {
                    envRow("Python / mlx-audio", ok: env.pythonPath != nil && env.hasMlxAudio)
                    envRow("ffmpeg", ok: env.ffmpegPath != nil)
                    envRow("parakeet-tdt-0.6b-v3", ok: env.hasModelCache)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                if !ModelManager.isAppleSilicon {
                    Label(l10n.nonArmWarning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else if ModelManager.memoryGB < 8 {
                    Label(l10n.lowMemoryWarning, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                if modelManager.isDownloading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(modelManager.downloadStatusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(l10n.cancel) {
                            modelManager.cancelDownload()
                        }
                        .controlSize(.small)
                    }
                } else if let err = modelManager.downloadError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                HStack {
                    if modelManager.canDownloadModel {
                        Button(l10n.downloadModel) {
                            modelManager.downloadModel(isRu: l10n.isRu)
                        }
                    } else if let env = modelManager.env, env.pythonPath == nil || !env.hasMlxAudio {
                        Button(l10n.copyInstallCommand) {
                            vm.copyToPasteboard(ModelManager.installCommand)
                        }
                    }

                    Button(l10n.recheckEnv) {
                        modelManager.refresh()
                    }
                    .disabled(modelManager.isChecking || modelManager.isDownloading)

                    Spacer()
                }

                LabeledContent(l10n.versionLabel) {
                    HStack(spacing: 8) {
                        Text(ModelManager.appVersionString)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await updater.checkForUpdates(isRu: l10n.isRu) }
                        } label: {
                            if updater.isChecking {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityLabel(l10n.checkForUpdates)
                            } else {
                                Text(l10n.checkForUpdates)
                            }
                        }
                        .controlSize(.small)
                        .disabled(updater.isChecking)
                    }
                }

                if let msg = updater.statusMessage {
                    HStack {
                        Label(
                            msg,
                            systemImage: updater.availableReleaseURL != nil ? "arrow.down.circle.fill" : "checkmark.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(updater.availableReleaseURL != nil ? Color.accentColor : .secondary)
                        Spacer()
                        if updater.availableReleaseURL != nil {
                            Button(l10n.downloadUpdate) {
                                updater.openLatestRelease()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                HStack {
                    Button(uiState.diagnosticsCopied ? l10n.copied : l10n.copyDiagnostics) {
                        vm.copyToPasteboard(service.diagnosticsText(), silent: false)
                        uiState.diagnosticsCopied = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1500))
                            uiState.diagnosticsCopied = false
                        }
                    }

                    Button(l10n.saveDiagnostics) {
                        saveDiagnosticsReport()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func saveDiagnosticsReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "transcribe-diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            try? Data(service.diagnosticsText().utf8).write(to: url, options: .atomic)
        }
    }

    private func envRow(_ label: String, ok: Bool) -> some View {
        LabeledContent(label) {
            Label(
                ok ? (l10n.isRu ? "Готово" : "Ready") : (l10n.isRu ? "Не найдено" : "Missing"),
                systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(ok ? .green : .orange)
        }
    }
}
