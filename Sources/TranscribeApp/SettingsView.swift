import SwiftUI

struct SettingsView: View {
    @ObservedObject var vm: ContentViewModel
    @ObservedObject var vocabulary: VocabularyStore
    @ObservedObject var history: HistoryStore
    @ObservedObject var haptics: HapticEngine

    private var l10n: L10n { L10n(language: vm.uiLanguage) }

    var body: some View {
        Form {
            Section(l10n.transcriptionMenu) {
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

                Toggle(l10n.autoCopyLabel, isOn: $vm.autoCopyEnabled)
            }

            Section(l10n.selfLearningSection) {
                Toggle(l10n.selfLearningLabel, isOn: $vocabulary.isEnabled)

                LabeledContent(l10n.vocabularyLabel) {
                    HStack {
                        Button(l10n.openVocabulary) {
                            vocabulary.openInFinder()
                        }
                        Button(l10n.resetVocabulary, role: .destructive) {
                            vocabulary.reset()
                        }
                        .disabled(vocabulary.termsCount == 0 && vocabulary.replacementsCount == 0)
                    }
                }
            }

            Section(l10n.generalSection) {
                Picker(l10n.interfaceLanguageLabel, selection: $vm.uiLanguage) {
                    ForEach(UILanguage.allCases) { lang in
                        Text(lang.displayName(ru: l10n.isRu)).tag(lang)
                    }
                }

                Toggle(l10n.hapticLabel, isOn: $haptics.isEnabled)

                LabeledContent(l10n.historyTitle) {
                    Button(l10n.showHistoryFile) {
                        history.openInFinder()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
