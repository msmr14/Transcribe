import Foundation
import AppKit
import NaturalLanguage
import os

private let vocabLogger = Logger(subsystem: "com.local.TranscribeApp", category: "Vocabulary")

struct VocabularyData: Codable {
    var replacements: [String: String] = [:]
    var terms: [String] = []
    var autoFixedCount: Int = 0
}

@MainActor
final class VocabularyStore: ObservableObject {
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "selfLearningEnabled")
        }
    }
    @Published private(set) var data: VocabularyData
    @Published var loadWarning: String?

    let fileURL: URL
    private let ioQueue = DispatchQueue(label: "com.local.TranscribeApp.vocabIO", qos: .utility)
    nonisolated private static let maxTerms = 200
    nonisolated private static let maxReplacements = 500
    private var lastLoadedModDate: Date?

    init() {
        if UserDefaults.standard.object(forKey: "selfLearningEnabled") == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: "selfLearningEnabled")
        }

        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("TranscribeApp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("vocabulary.json")

        self.data = VocabularyData()
        load()
    }

    var termsCount: Int { data.terms.count }
    var replacementsCount: Int { data.replacements.count }
    var autoFixedCount: Int { data.autoFixedCount }

    /// Runs vocabulary replacements, spellcheck cleanup, and named-entity capitalization off the main thread.
    func processTranscriptionAsync(_ text: String, language: TranscriptionLanguage) async -> String {
        guard isEnabled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return text
        }
        let snapshot = data
        let outcome = await Task.detached(priority: .userInitiated) {
            Self.processText(text, language: language, vocabulary: snapshot)
        }.value
        if outcome.fixedCount > 0 {
            data.autoFixedCount += outcome.fixedCount
            saveAsync()
        }
        return outcome.text
    }

    nonisolated private static func processText(
        _ text: String,
        language: TranscriptionLanguage,
        vocabulary: VocabularyData
    ) -> (text: String, fixedCount: Int) {
        var result = text

        // 1. Apply learned replacements in a single pass with Unicode word boundaries
        if !vocabulary.replacements.isEmpty {
            result = applyReplacements(vocabulary.replacements, to: result)
        }

        // 2. Conservative artifact cleanup via macOS NSSpellChecker (only when language is explicit)
        var fixedCount = 0
        let spellLang: String? = {
            switch language {
            case .ru: return "ru"
            case .en: return "en"
            case .auto: return nil
            }
        }()

        if let spellLang {
            let checker = NSSpellChecker.shared
            let docTag = NSSpellChecker.uniqueSpellDocumentTag()
            defer { checker.closeSpellDocument(withTag: docTag) }

            let nsText = result as NSString
            let maxScanLength = min(nsText.length, 40_000)
            var corrections: [(NSRange, String)] = []
            var offset = 0
            let knownTerms = Set(vocabulary.terms.map { $0.lowercased() })

            while offset < maxScanLength {
                let range = checker.checkSpelling(
                    of: result,
                    startingAt: offset,
                    language: spellLang,
                    wrap: false,
                    inSpellDocumentWithTag: docTag,
                    wordCount: nil
                )
                if range.location == NSNotFound || range.length == 0 {
                    break
                }
                let word = nsText.substring(with: range)
                offset = range.location + range.length

                // Skip short tokens, ALL-CAPS, mixed camelCase (iPhone/macOS), digits, or known terms
                if word.count < 5
                    || word == word.uppercased()
                    || hasInternalUppercase(word)
                    || word.rangeOfCharacter(from: .decimalDigits) != nil
                    || knownTerms.contains(word.lowercased()) {
                    continue
                }

                let maxDist = word.count <= 6 ? 1 : 2
                if let guesses = checker.guesses(forWordRange: range, in: result, language: spellLang, inSpellDocumentWithTag: docTag),
                   let best = guesses.first,
                   !best.contains(" "),
                   levenshteinDistance(word.lowercased(), best.lowercased()) <= maxDist {
                    let adjusted = matchCase(of: word, to: best)
                    corrections.append((range, adjusted))
                }
            }

            if !corrections.isEmpty {
                let mutable = NSMutableString(string: result)
                for (range, replacement) in corrections.reversed() {
                    mutable.replaceCharacters(in: range, with: replacement)
                }
                result = mutable as String
                fixedCount = corrections.count
            }
        }

        // 3. Proper-noun capitalization via NaturalLanguage
        result = capitalizeNamedEntities(result)

        return (result, fixedCount)
    }

    nonisolated private static func hasInternalUppercase(_ word: String) -> Bool {
        guard word.count > 1 else { return false }
        return word.dropFirst().contains(where: { $0.isUppercase })
    }

    nonisolated private static func capitalizeNamedEntities(_ text: String) -> String {
        guard text.count <= 40_000 else { return text }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        let targetTags: Set<NLTag> = [.personalName, .placeName, .organizationName]

        var edits: [(Range<String.Index>, String)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, tokenRange in
            if let tag, targetTags.contains(tag) {
                let slice = String(text[tokenRange])
                if let first = slice.first, first.isLowercase, slice.count >= 3, !hasInternalUppercase(slice) {
                    let capitalized = slice.split(separator: " ", omittingEmptySubsequences: false)
                        .map { part -> String in
                            guard let f = part.first, f.isLowercase, part.count >= 3 else { return String(part) }
                            return f.uppercased() + part.dropFirst()
                        }
                        .joined(separator: " ")
                    if capitalized != slice {
                        edits.append((tokenRange, capitalized))
                    }
                }
            }
            return true
        }

        guard !edits.isEmpty else { return text }
        var output = text
        for (range, replacement) in edits.reversed() {
            output.replaceSubrange(range, with: replacement)
        }
        return output
    }

    /// Non-blocking wrapper so UI interactions (opening History, Copy, Save) never stall on diffing.
    func learnAsync(original: String, edited: String) {
        guard isEnabled, original != edited else { return }
        let existing = data
        Task.detached(priority: .utility) { [weak self] in
            let updated = Self.computeLearnedData(original: original, edited: edited, from: existing)
            guard let updated else { return }
            await MainActor.run { [weak self] in
                guard let self, self.isEnabled else { return }
                self.data = updated
                self.saveAsync()
            }
        }
    }

    /// Learns conservatively from explicit user edits on TXT transcripts.
    /// Only saves close spelling/casing fixes (edit distance <= 2) so semantic rewrites never poison future transcripts.
    func learn(original: String, edited: String) {
        guard isEnabled, original != edited else { return }
        guard let updated = Self.computeLearnedData(original: original, edited: edited, from: data) else { return }
        data = updated
        saveAsync()
    }

    nonisolated private static func computeLearnedData(
        original: String,
        edited: String,
        from current: VocabularyData
    ) -> VocabularyData? {
        let origTokens = tokenizeWords(original)
        let editTokens = tokenizeWords(edited)
        guard !origTokens.isEmpty, !editTokens.isEmpty else { return nil }

        // Skip huge wholesale rewrites / pastes
        let countDelta = abs(origTokens.count - editTokens.count)
        guard countDelta <= max(5, origTokens.count / 10) else { return nil }

        var next = current
        var changed = false

        func addTerm(_ term: String) {
            let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count >= 3 else { return }
            if !next.terms.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
                next.terms.append(cleaned)
                if next.terms.count > maxTerms {
                    next.terms.removeFirst(next.terms.count - maxTerms)
                }
            }
        }

        if origTokens.count == editTokens.count {
            for (oldWord, newWord) in zip(origTokens, editTokens) {
                guard oldWord != newWord, oldWord.count >= 4, newWord.count >= 4 else { continue }
                let oldLower = oldWord.lowercased()
                let newLower = newWord.lowercased()
                let isCasingFix = (oldLower == newLower)
                let dist = levenshteinDistance(oldLower, newLower)
                if isCasingFix || (dist <= 2 && abs(oldWord.count - newWord.count) <= 2) {
                    next.replacements[oldLower] = newWord
                    addTerm(newWord)
                    changed = true
                }
            }
        } else {
            let diff = editTokens.difference(from: origTokens)
            for change in diff {
                if case .insert(_, let element, _) = change,
                   element.count >= 4,
                   element.first?.isUppercase == true {
                    addTerm(element)
                    changed = true
                }
            }
        }

        if next.replacements.count > maxReplacements {
            let overflow = next.replacements.count - maxReplacements
            for key in next.replacements.keys.sorted().prefix(overflow) {
                next.replacements.removeValue(forKey: key)
            }
        }

        return changed ? next : nil
    }

    func reset() {
        data = VocabularyData()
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
        let snapshot = data
        let url = fileURL
        ioQueue.sync {
            Self.writeSnapshot(snapshot, to: url)
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            data = VocabularyData()
            return
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        lastLoadedModDate = attrs?[.modificationDate] as? Date
        guard let raw = try? Data(contentsOf: fileURL) else {
            vocabLogger.error("Failed to read vocabulary.json")
            loadWarning = "Failed to read vocabulary.json"
            data = VocabularyData()
            return
        }
        do {
            data = try JSONDecoder().decode(VocabularyData.self, from: raw)
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let backupURL = fileURL.deletingLastPathComponent()
                .appendingPathComponent("vocabulary.corrupt-\(stamp).json")
            try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            vocabLogger.error("Corrupt vocabulary.json backed up: \(error.localizedDescription, privacy: .public)")
            loadWarning = "vocabulary.json was corrupted and backed up to \(backupURL.lastPathComponent)"
            data = VocabularyData()
        }
    }

    private func reloadIfModifiedExternally() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let modDate = attrs[.modificationDate] as? Date,
              let last = lastLoadedModDate,
              modDate > last,
              let raw = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(VocabularyData.self, from: raw) else {
            return
        }
        data = decoded
        lastLoadedModDate = modDate
    }

    private func saveAsync() {
        let snapshot = data
        let url = fileURL
        ioQueue.async { [weak self] in
            Self.writeSnapshot(snapshot, to: url)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let newDate = attrs?[.modificationDate] as? Date
            Task { @MainActor [weak self] in
                self?.lastLoadedModDate = newDate
            }
        }
    }

    nonisolated private static func writeSnapshot(_ snapshot: VocabularyData, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let encoded = try encoder.encode(snapshot)
            try encoded.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            vocabLogger.error("Failed to save vocabulary.json: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static let wordRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "[\\p{L}\\p{N}]+(?:[-'’][\\p{L}\\p{N}]+)*")
    }()

    private final class ReplacementRegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var keySignature: [String] = []
        private var regex: NSRegularExpression?

        func regex(for sortedKeys: [String]) -> NSRegularExpression? {
            lock.lock()
            defer { lock.unlock() }
            if sortedKeys == keySignature, let regex {
                return regex
            }
            let alternation = sortedKeys.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            let pattern = "(?<![\\p{L}\\p{N}])(?:\(alternation))(?![\\p{L}\\p{N}])"
            let compiled = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            keySignature = sortedKeys
            regex = compiled
            return compiled
        }
    }

    nonisolated private static let replacementCache = ReplacementRegexCache()

    nonisolated private static func tokenizeWords(_ text: String) -> [String] {
        var tokens: [String] = []
        guard let regex = wordRegex else {
            return text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        tokens.reserveCapacity(matches.count)
        for m in matches {
            tokens.append(nsText.substring(with: m.range))
        }
        return tokens
    }

    nonisolated private static func applyReplacements(_ replacements: [String: String], to text: String) -> String {
        let lookup = Dictionary(
            uniqueKeysWithValues: replacements
                .filter { !$0.key.isEmpty && $0.key != $0.value }
                .map { ($0.key.lowercased(), $0.value) }
        )
        guard !lookup.isEmpty else { return text }

        let sortedKeys = lookup.keys.sorted { $0.count > $1.count }
        guard let regex = replacementCache.regex(for: sortedKeys) else {
            return text
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let found = nsText.substring(with: match.range)
            if let replacement = lookup[found.lowercased()] {
                let adjusted = matchCase(of: found, to: replacement)
                mutable.replaceCharacters(in: match.range, with: adjusted)
            }
        }
        return mutable as String
    }

    nonisolated private static func matchCase(of source: String, to target: String) -> String {
        guard let first = source.first, let targetFirst = target.first else { return target }
        if source.count > 1 && source == source.uppercased() && source != source.lowercased() {
            return target.uppercased()
        }
        if first.isUppercase && !targetFirst.isUppercase && !hasInternalUppercase(target) {
            return targetFirst.uppercased() + target.dropFirst()
        }
        return target
    }

    nonisolated private static func levenshteinDistance(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var prev = Array(0...bChars.count)
        var curr = Array(repeating: 0, count: bChars.count + 1)
        for i in 1...aChars.count {
            curr[0] = i
            for j in 1...bChars.count {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[bChars.count]
    }
}
