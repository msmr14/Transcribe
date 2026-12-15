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
    var quitApp: String { isRu ? "Завершить Transcribe" : "Quit Transcribe" }
    var openVocabulary: String { isRu ? "Открыть словарь…" : "Show Vocabulary…" }
    var resetVocabulary: String { isRu ? "Сбросить словарь" : "Reset Vocabulary" }
    var vocabularyLabel: String { isRu ? "Словарь" : "Vocabulary" }
    var selfLearningSection: String { isRu ? "Самообучение" : "Self-Learning" }
    var generalSection: String { isRu ? "Основные" : "General" }
    var findInText: String { isRu ? "Найти в тексте…" : "Find in Text…" }
    var moreActions: String { isRu ? "Действия" : "More" }
    var cancelTranscription: String { isRu ? "Отменить транскрибацию" : "Cancel Transcription" }
    var autoDetect: String { isRu ? "Автоопределение" : "Auto-detect" }

    // Idle
    var dropPrompt: String { isRu ? "Перетащите аудио или видео" : "Drop audio or video" }
    var chooseFile: String { isRu ? "Выбрать файл…" : "Choose File…" }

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
    var saveHelp: String { isRu ? "Сохранить файл (⌘S)" : "Save file (⌘S)" }
    var shareHelp: String { isRu ? "Поделиться" : "Share" }
    var copy: String { isRu ? "Копировать" : "Copy" }
    var copied: String { isRu ? "Скопировано" : "Copied" }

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
    var ok: String { "OK" }

    // History
    var historyTitle: String { isRu ? "История" : "History" }
    var showHistory: String { isRu ? "История транскрибаций…" : "Transcription History…" }
    var recentMenu: String { isRu ? "Недавние" : "Recent" }
    var historyEmpty: String { isRu ? "История пуста" : "No transcriptions yet" }
    var historySearchPlaceholder: String { isRu ? "Поиск по истории…" : "Search history…" }
    var historyNoMatches: String { isRu ? "Ничего не найдено" : "No matches found" }
    var clearHistory: String { isRu ? "Очистить" : "Clear" }
    var clearHistoryConfirmTitle: String { isRu ? "Очистить всю историю?" : "Clear all history?" }
    var clearHistoryConfirmMessage: String { isRu ? "Все сохранённые транскрибации будут удалены без возможности восстановления." : "All saved transcriptions will be permanently deleted." }
    var deleteItem: String { isRu ? "Удалить" : "Delete" }
    var openHistoryItem: String { isRu ? "Открыть" : "Open" }
    var done: String { isRu ? "Готово" : "Done" }
    var showHistoryFile: String { isRu ? "Показать файл истории…" : "Show History File…" }
}
