import Foundation

enum UILanguage: String, CaseIterable, Identifiable {
    case system
    case ru
    case en

    var id: String { rawValue }

    var isRussian: Bool {
        switch self {
        case .ru:
            return true
        case .en:
            return false
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.hasPrefix("ru")
        }
    }

    func displayName(ru: Bool) -> String {
        switch self {
        case .system: return ru ? "Системный" : "System"
        case .ru: return "Русский"
        case .en: return "English"
        }
    }
}

struct L10n {
    let isRu: Bool

    init(language: UILanguage) {
        self.isRu = language.isRussian
    }

    // Menu
    var openFile: String { isRu ? "Открыть файл…" : "Open File…" }
    var newFile: String { isRu ? "Новый файл" : "New File" }
    var saveResult: String { isRu ? "Сохранить результат…" : "Save Result…" }
    var revealInFinder: String { isRu ? "Показать в Finder" : "Reveal in Finder" }
    var zoomIn: String { isRu ? "Увеличить текст" : "Larger Text" }
    var zoomOut: String { isRu ? "Уменьшить текст" : "Smaller Text" }
    var zoomReset: String { isRu ? "Размер по умолчанию" : "Actual Size" }
    var pasteFile: String { isRu ? "Вставить файл из буфера" : "Paste File from Clipboard" }
    var copyTranscription: String { isRu ? "Копировать транскрибацию" : "Copy Transcription" }
    var transcriptionMenu: String { isRu ? "Транскрибация" : "Transcription" }
    var languageLabel: String { isRu ? "Язык" : "Language" }
    var formatLabel: String { isRu ? "Формат" : "Format" }
    var interfaceLanguageLabel: String { isRu ? "Язык интерфейса" : "Interface Language" }
    var selfLearningLabel: String { isRu ? "Самообучение и автокоррекция" : "Self-Learning & Auto-Fix" }
    var autoCopyLabel: String { isRu ? "Автокопировать результат" : "Auto-Copy Result" }
    var hapticLabel: String { isRu ? "Тактильный отклик трекпада" : "Trackpad Haptics" }
    var recordVoice: String { isRu ? "Записать голос" : "Record Voice" }
    var stopRecording: String { isRu ? "Готово" : "Done" }
    var recordingNow: String { isRu ? "Идёт запись…" : "Recording…" }
    var showWindow: String { isRu ? "Открыть Transcribe" : "Show Transcribe" }
    var settingsMenu: String { isRu ? "Настройки…" : "Settings…" }
    var quitApp: String { isRu ? "Завершить Transcribe" : "Quit Transcribe" }
    var openVocabulary: String { isRu ? "Открыть словарь…" : "Show Vocabulary…" }
    var resetVocabulary: String { isRu ? "Сбросить словарь" : "Reset Vocabulary" }
    var resetVocabularyConfirmTitle: String { isRu ? "Сбросить словарь?" : "Reset vocabulary?" }
    var resetVocabularyConfirmMessage: String { isRu ? "Все выученные термины и замены будут удалены без возможности восстановления." : "All learned terms and replacements will be permanently deleted." }
    var vocabularyLabel: String { isRu ? "Словарь" : "Vocabulary" }
    var selfLearningSection: String { isRu ? "Самообучение" : "Self-Learning" }
    var generalSection: String { isRu ? "Основные" : "General" }
    var environmentSection: String { isRu ? "Среда выполнения" : "Runtime Environment" }
    var copyDiagnostics: String { isRu ? "Скопировать диагностику" : "Copy Diagnostics" }
    var saveDiagnostics: String { isRu ? "Сохранить отчёт…" : "Save Diagnostics…" }
    var downloadModel: String { isRu ? "Скачать модель (~2.5 ГБ)" : "Download Model (~2.5 GB)" }
    var recheckEnv: String { isRu ? "Проверить заново" : "Recheck" }
    var copyInstallCommand: String { isRu ? "Скопировать команду установки" : "Copy Setup Command" }
    var setupMissingDeps: String { isRu ? "Не найдены Python / mlx-audio" : "Python / mlx-audio missing" }
    var setupMissingModel: String { isRu ? "Модель не загружена (~2.5 ГБ)" : "Model not downloaded (~2.5 GB)" }
    var lowMemoryWarning: String { isRu ? "Рекомендуется минимум 8 ГБ объединённой памяти." : "At least 8 GB of unified memory is recommended." }
    var nonArmWarning: String { isRu ? "Для работы MLX требуется Mac с Apple Silicon." : "Apple Silicon Mac is required for local MLX inference." }
    var engineLabel: String { isRu ? "Движок" : "Engine" }
    var useAppleSpeechButton: String { isRu ? "Включить Apple Speech" : "Use Apple Speech" }
    var appleSpeechNote: String { isRu ? "Использует системные офлайн-модели macOS 27 (RU/EN, без Python и ffmpeg)." : "Uses built-in macOS 27 on-device speech models (RU/EN, no Python or ffmpeg)." }
    var aiOnDeviceNote: String { isRu ? "Работает 100% на устройстве через Apple Intelligence — без API-ключа, Keychain и интернета." : "Runs 100% on-device via Apple Intelligence — no API key, Keychain, or internet." }
    var versionLabel: String { isRu ? "Версия" : "Version" }
    var micLevelLabel: String { isRu ? "Уровень микрофона" : "Microphone level" }
    var globalHotkeyLabel: String { isRu ? "Глобальный вызов" : "Global Hotkey" }
    var openSystemSettings: String { isRu ? "Открыть настройки…" : "Open System Settings…" }
    var findInText: String { isRu ? "Найти в тексте…" : "Find in Text…" }
    var cancelTranscription: String { isRu ? "Отменить транскрибацию" : "Cancel Transcription" }
    var voiceRecordingTitle: String { isRu ? "Голосовая запись" : "Voice Recording" }
    var checkForUpdates: String { isRu ? "Проверить обновления…" : "Check for Updates…" }
    var downloadUpdate: String { isRu ? "Открыть релиз" : "Open Release" }

    func vocabularyStats(terms: Int, replacements: Int, fixed: Int) -> String {
        isRu
            ? "Терминов: \(terms) · Замен: \(replacements) · Автоисправлений: \(fixed)"
            : "Terms: \(terms) · Replacements: \(replacements) · Auto-fixed: \(fixed)"
    }

    // AI API
    var aiSection: String { isRu ? "ИИ по API" : "AI API" }
    var aiEnable: String { isRu ? "Включить ИИ-коррекцию текста" : "Enable AI text polishing" }
    var aiAutoPolish: String { isRu ? "Автоматически после транскрибации (только TXT)" : "Automatically after transcription (TXT only)" }
    var aiProvider: String { isRu ? "Провайдер" : "Provider" }
    var aiBaseURL: String { isRu ? "Базовый URL" : "Base URL" }
    var aiModel: String { isRu ? "Модель" : "Model" }
    var aiReasoningEffort: String { isRu ? "Усилие рассуждения" : "Reasoning effort" }
    var aiEffortDefault: String { isRu ? "По умолчанию" : "Default" }
    var aiModelsFromList: String { isRu ? "Модель из списка" : "Model from list" }
    var aiAPIKey: String { isRu ? "API-ключ" : "API Key" }
    var aiAPIKeyOptional: String { isRu ? "API-ключ (необязательно)" : "API Key (optional)" }
    var aiKeyStatus: String { isRu ? "Статус ключа" : "Key status" }
    var aiSaveKey: String { isRu ? "Сохранить ключ" : "Save Key" }
    var aiDeleteKey: String { isRu ? "Удалить ключ" : "Delete Key" }
    var aiKeySaved: String { isRu ? "Ключ сохранён" : "Key saved" }
    var aiKeyNotSaved: String { isRu ? "Ключ не сохранён" : "No key saved" }
    var aiKeyInaccessible: String {
        isRu
            ? "Нет доступа к записи в Keychain (удалите старую запись в Связке ключей или сохраните заново)"
            : "Keychain entry inaccessible (remove the stale entry in Keychain Access or save again)"
    }
    var aiTestConnection: String { isRu ? "Проверить соединение" : "Test Connection" }
    var aiTesting: String { isRu ? "Проверка соединения" : "Testing connection" }
    var aiPolishButton: String { isRu ? "ИИ-коррекция" : "AI Polish" }
    var aiRestoreOriginal: String { isRu ? "Вернуть исходный текст" : "Restore Original" }
    var aiResetCircuit: String { isRu ? "Сбросить блокировку" : "Reset Lock" }
    var aiPrivacyNote: String {
        isRu
            ? "Если включено, распознанный текст (без аудио и файла) отправляется выбранному провайдеру по HTTPS. Ключ хранится только в Keychain и запрашивается только при явных действиях. При ошибке сети сохраняется локальный текст."
            : "When enabled, recognized text (no audio or file) is sent to the selected provider over HTTPS. The key is stored only in Keychain and read only on explicit actions. On network failure the local text is kept."
    }
    var aiCircuitOpen: String { isRu ? "ИИ временно приостановлен после нескольких сбоев" : "AI temporarily paused after repeated failures" }

    func aiProgress(current: Int, total: Int) -> String {
        isRu ? "ИИ-коррекция: часть \(current) из \(total)" : "AI polishing: part \(current) of \(total)"
    }

    var aiSummaryWindowTitle: String { isRu ? "Итог" : "Summary" }
    var aiShowSummary: String { isRu ? "Показать итог" : "Show Summary" }
    var aiSummaryUnavailable: String {
        isRu
            ? "Не удалось составить итог: сохранён полный текст без него."
            : "Could not produce the summary: the full text was kept without it."
    }

    func aiFallbackNotice(chunks: Int) -> String {
        isRu
            ? "ИИ недоступен для части текста (\(chunks)): сохранён локальный вариант."
            : "AI unavailable for part of the text (\(chunks)): local text kept."
    }

    // Idle
    var dropPrompt: String { isRu ? "Перетащите аудио или видео" : "Drop audio or video" }
    var chooseFile: String { isRu ? "Выбрать файл…" : "Choose File…" }
    var unsupportedDropNotice: String { isRu ? "Формат файла не поддерживается." : "Unsupported file format." }

    // Processing
    var loadingModel: String { isRu ? "Загрузка модели в GPU…" : "Loading model to GPU…" }
    var warmingUpModel: String { isRu ? "Прогрев модели в GPU…" : "Warming up model…" }
    var transcribing: String { isRu ? "Распознавание речи…" : "Transcribing…" }
    var polishing: String { isRu ? "ИИ-коррекция текста…" : "AI polishing text…" }
    var cancel: String { isRu ? "Отмена" : "Cancel" }

    func queueProgress(current: Int, total: Int) -> String {
        isRu ? "Файл \(current) из \(total)" : "File \(current) of \(total)"
    }

    // Result
    var noSpeechDetected: String { isRu ? "Текст не распознан" : "No speech detected" }
    var readOnlyBatchHint: String { isRu ? "Объединённый просмотр — выберите отдельный файл в заголовке окна для редактирования." : "Combined view — select an individual file from the title menu to edit." }
    var saveHelp: String { isRu ? "Сохранить файл (⌘S)" : "Save file (⌘S)" }
    var shareHelp: String { isRu ? "Поделиться" : "Share" }
    var copy: String { isRu ? "Копировать" : "Copy" }
    var copied: String { isRu ? "Скопировано" : "Copied" }
    var fileMissingNotice: String { isRu ? "Исходный файл перемещён или удалён." : "Source file was moved or deleted." }

    func allFiles(_ count: Int) -> String {
        isRu ? "Все файлы (\(count))" : "All Files (\(count))"
    }

    func filesCountTitle(_ count: Int) -> String {
        if isRu {
            let mod10 = count % 10
            let mod100 = count % 100
            if mod10 == 1 && mod100 != 11 { return "\(count) файл" }
            if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "\(count) файла" }
            return "\(count) файлов"
        }
        return count == 1 ? "1 file" : "\(count) files"
    }

    // Alerts & Errors
    var errorTitle: String { isRu ? "Ошибка транскрибации" : "Transcription Failed" }
    var noticeTitle: String { isRu ? "Уведомление" : "Notice" }
    var ok: String { "OK" }
    var urlConfirmTitle: String { isRu ? "Транскрибировать файл?" : "Transcribe file?" }
    var urlConfirmAction: String { isRu ? "Транскрибировать" : "Transcribe" }

    func urlConfirmMessage(path: String, sendsToAI: Bool) -> String {
        if isRu {
            let aiNote = sendsToAI ? "\n\nВнимание: включена автокоррекция ИИ — текст будет отправлен выбранному провайдеру." : ""
            return "Внешняя ссылка запросила расшифровку файла:\n\(path)\(aiNote)"
        }
        let aiNote = sendsToAI ? "\n\nNote: AI auto-polish is enabled — the transcript will be sent to your configured provider." : ""
        return "An external link requested transcription of:\n\(path)\(aiNote)"
    }

    // History
    var historyTitle: String { isRu ? "История" : "History" }
    var showHistory: String { isRu ? "История транскрибаций…" : "Transcription History…" }
    var recentMenu: String { isRu ? "Недавние" : "Recent" }
    var historyEmpty: String { isRu ? "История пуста" : "No transcriptions yet" }
    var historySearchPlaceholder: String { isRu ? "Поиск по истории…" : "Search history…" }
    var clearHistory: String { isRu ? "Очистить историю" : "Clear History" }
    var clearHistoryConfirmTitle: String { isRu ? "Очистить всю историю?" : "Clear all history?" }
    var clearHistoryConfirmMessage: String { isRu ? "Все сохранённые транскрибации будут удалены без возможности восстановления." : "All saved transcriptions will be permanently deleted." }
    var deleteItem: String { isRu ? "Удалить" : "Delete" }
    var done: String { isRu ? "Готово" : "Done" }
    var showHistoryFile: String { isRu ? "Показать файл истории…" : "Show History File…" }

    func historyCount(_ count: Int) -> String {
        isRu ? "Записей: \(count)" : "\(count) items"
    }

    func andMore(_ count: Int) -> String {
        isRu ? "…и ещё \(count)" : "…and \(count) more"
    }
}
