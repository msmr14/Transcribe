import Foundation
import AppKit
import os

private let historyLogger = Logger(subsystem: "com.local.TranscribeApp", category: "History")

/// Lightweight, Equatable row projection so SwiftUI List never diffs 20 KB transcript strings.
struct HistoryRowSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let fileName: String
    let previewText: String
    let formatLabel: String
    let createdAt: Date
    let hasSourcePath: Bool
}

struct TranscriptionHistoryItem: Identifiable, Codable, Equatable {
    let id: UUID
    var fileName: String
    var sourcePath: String?
    var text: String
    var format: TranscriptionFormat
    var language: TranscriptionLanguage
    var createdAt: Date
    var aiSummary: String?
    private(set) var previewText: String

    enum CodingKeys: String, CodingKey {
        case id, fileName, sourcePath, text, format, language, createdAt, aiSummary, previewText
    }

    init(
        id: UUID = UUID(),
        fileName: String,
        sourcePath: String? = nil,
        text: String,
        format: TranscriptionFormat,
        language: TranscriptionLanguage,
        createdAt: Date = Date(),
        aiSummary: String? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.sourcePath = sourcePath
        self.text = text
        self.format = format
        self.language = language
        self.createdAt = createdAt
        self.aiSummary = aiSummary
        self.previewText = Self.makePreview(from: text)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fileName = try container.decode(String.self, forKey: .fileName)
        sourcePath = try container.decodeIfPresent(String.self, forKey: .sourcePath)
        text = try container.decode(String.self, forKey: .text)
        format = try container.decode(TranscriptionFormat.self, forKey: .format)
        language = try container.decode(TranscriptionLanguage.self, forKey: .language)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        aiSummary = try container.decodeIfPresent(String.self, forKey: .aiSummary)
        previewText = try container.decodeIfPresent(String.self, forKey: .previewText)
            ?? Self.makePreview(from: text)
    }

    var rowSummary: HistoryRowSummary {
        HistoryRowSummary(
            id: id,
            fileName: fileName,
            previewText: previewText,
            formatLabel: format.displayName,
            createdAt: createdAt,
            hasSourcePath: !(sourcePath?.isEmpty ?? true)
        )
    }

    mutating func updateText(_ newText: String) {
        text = newText
        previewText = Self.makePreview(from: newText)
    }

    static func makePreview(from text: String) -> String {
        let slice = text.prefix(400)
        return slice
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .prefix(240)
            .description
    }

    var sourceURL: URL? {
        guard let sourcePath, !sourcePath.isEmpty else { return nil }
        return URL(fileURLWithPath: sourcePath)
    }
}

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var rows: [HistoryRowSummary] = []
    @Published var loadWarning: String?

    private(set) var items: [TranscriptionHistoryItem] = []
    private var itemsByID: [UUID: Int] = [:]

    let fileURL: URL
    private let maxItems = 200
    private let ioQueue = DispatchQueue(label: "com.local.TranscribeApp.historyIO", qos: .utility)

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("TranscribeApp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    func item(id: UUID) -> TranscriptionHistoryItem? {
        guard let idx = itemsByID[id], idx < items.count else { return nil }
        return items[idx]
    }

    private func rebuildIndex() {
        itemsByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($1.id, $0) })
        rows = items.map(\.rowSummary)
    }

    @discardableResult
    func add(
        fileName: String,
        sourceURL: URL?,
        text: String,
        format: TranscriptionFormat,
        language: TranscriptionLanguage,
        aiSummary: String? = nil
    ) -> TranscriptionHistoryItem {
        let item = TranscriptionHistoryItem(
            fileName: fileName,
            sourcePath: sourceURL?.path,
            text: text,
            format: format,
            language: language,
            createdAt: Date(),
            aiSummary: aiSummary
        )
        items.insert(item, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
        rebuildIndex()
        saveAsync()
        return item
    }

    func updateText(id: UUID, newText: String) {
        guard let index = itemsByID[id], index < items.count else { return }
        guard items[index].text != newText else { return }
        items[index].updateText(newText)
        if index < rows.count {
            let newRow = items[index].rowSummary
            if rows[index] != newRow {
                rows[index] = newRow
            }
        }
        saveAsync()
    }

    func updateSummary(id: UUID, summary: String?) {
        guard let index = itemsByID[id], index < items.count else { return }
        guard items[index].aiSummary != summary else { return }
        items[index].aiSummary = summary
        saveAsync()
    }

    func delete(id: UUID) {
        items.removeAll { $0.id == id }
        rebuildIndex()
        saveAsync()
    }

    func delete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        rebuildIndex()
        saveAsync()
    }

    func clearAll() {
        items.removeAll()
        rebuildIndex()
        saveAsync()
    }

    func openInFinder() {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else {
            NSWorkspace.shared.open(fileURL.deletingLastPathComponent())
        }
    }

    func flushSync() {
        let snapshot = items
        let url = fileURL
        ioQueue.sync {
            Self.writeSnapshot(snapshot, to: url)
        }
    }

    /// Runs case-insensitive search off @MainActor over filename + full text, returning matching row IDs.
    func searchIDs(query: String) async -> Set<UUID> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Set(rows.map(\.id)) }
        let entries = items.map { ($0.id, $0.fileName, $0.text) }
        return await Task.detached(priority: .userInitiated) {
            var matched = Set<UUID>()
            for (id, fileName, text) in entries {
                if fileName.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || text.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                    matched.insert(id)
                }
            }
            return matched
        }.value
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            items = []
            rebuildIndex()
            return
        }
        guard let raw = try? Data(contentsOf: fileURL) else {
            historyLogger.error("Failed to read history.json")
            loadWarning = "Failed to read history.json"
            items = []
            rebuildIndex()
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            items = try decoder.decode([TranscriptionHistoryItem].self, from: raw)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let backupURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent("history.corrupt-\(stamp).json")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            historyLogger.error("Corrupt history.json backed up to \(backupURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            loadWarning = "history.json was corrupted and backed up to \(backupURL.lastPathComponent)"
            items = []
        }
        rebuildIndex()
    }

    private func saveAsync() {
        let snapshot = items
        let url = fileURL
        ioQueue.async {
            Self.writeSnapshot(snapshot, to: url)
        }
    }

    nonisolated private static func writeSnapshot(_ snapshot: [TranscriptionHistoryItem], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let encoded = try encoder.encode(snapshot)
            try encoded.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            historyLogger.error("Failed to save history.json: \(error.localizedDescription, privacy: .public)")
        }
    }
}
