import Foundation
import AppKit

struct TranscriptionHistoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    var fileName: String
    var sourcePath: String?
    var text: String
    var format: TranscriptionFormat
    var language: TranscriptionLanguage
    var createdAt: Date

    init(
        id: UUID = UUID(),
        fileName: String,
        sourcePath: String? = nil,
        text: String,
        format: TranscriptionFormat,
        language: TranscriptionLanguage,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.sourcePath = sourcePath
        self.text = text
        self.format = format
        self.language = language
        self.createdAt = createdAt
    }

    var sourceURL: URL? {
        guard let sourcePath, FileManager.default.fileExists(atPath: sourcePath) else {
            return nil
        }
        return URL(fileURLWithPath: sourcePath)
    }

    var previewText: String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [TranscriptionHistoryItem] = []

    let fileURL: URL
    private let maxItems = 200

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("TranscribeApp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    @discardableResult
    func add(
        fileName: String,
        sourceURL: URL?,
        text: String,
        format: TranscriptionFormat,
        language: TranscriptionLanguage
    ) -> TranscriptionHistoryItem {
        let item = TranscriptionHistoryItem(
            fileName: fileName,
            sourcePath: sourceURL?.path,
            text: text,
            format: format,
            language: language,
            createdAt: Date()
        )
        items.insert(item, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
        save()
        return item
    }

    func updateText(id: UUID, newText: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        guard items[index].text != newText else { return }
        items[index].text = newText
        save()
    }

    func delete(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        items.removeAll()
        save()
    }

    func openInFinder() {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            save()
        }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    private func load() {
        guard let raw = try? Data(contentsOf: fileURL) else {
            items = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([TranscriptionHistoryItem].self, from: raw) {
            items = decoded
        } else {
            items = []
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let encoded = try? encoder.encode(items) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }
}
