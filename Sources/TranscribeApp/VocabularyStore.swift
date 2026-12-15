import Foundation
import AppKit
import NaturalLanguage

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

    let fileURL: URL

    init() {
        if UserDefaults.standard.object(forKey: "selfLearningEnabled") == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: "selfLearningEnabled")
        }

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("TranscribeApp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("vocabulary.json")

        if let raw = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(VocabularyData.self, from: raw) {
            self.data = decoded
        } else {
            self.data = VocabularyData()
        }
    }

    var termsCount: Int { data.terms.count }
    var replacementsCount: Int { data.replacements.count }

    /// Applies learned replacements and lightweight macOS NSSpellChecker artifact cleanup
    func processTranscription(_ text: String, language: TranscriptionLanguage) -> String {
        guard isEnabled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return text
        }

        var result = text

        // 1. Apply learned word/phrase replacements (case-preserving on first letter)
        for (wrong, right) in data.replacements.sorted(by: { $0.key.count > $1.key.count }) {
            guard !wrong.isEmpty, wrong != right else { continue }
            result = replaceWholeWord(in: result, target: wrong, replacement: right)
        }

        // 2. Lightweight artifact detection via native macOS NSSpellChecker
        let spellLang: String? = {
            switch language {
            case .ru: return "ru"
            case .en: return "en"
            case .auto: return nil
            }
        }()

        let checker = NSSpellChecker.shared
        let nsText = result as NSString
        let maxScanLength = min(nsText.length, 20_000)
        var corrections: [(NSRange, String)] = []
        var offset = 0

        while offset < maxScanLength {
            let range = checker.checkSpelling(
                of: result,
                startingAt: offset,
                language: spellLang,
                wrap: false,
                inSpellDocumentWithTag: 0,
                wordCount: nil
            )
            if range.location == NSNotFound || range.length == 0 {
                break
            }
            let word = nsText.substring(with: range)
            offset = range.location + range.length

            // Skip short tokens, numbers, ALL-CAPS acronyms, mixed-script/digit tokens, or known user terms
            if word.count < 4
                || word == word.uppercased()
                || word.rangeOfCharacter(from: .decimalDigits) != nil
                || data.terms.contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) {
                continue
            }

            if let guesses = checker.guesses(forWordRange: range, in: result, language: spellLang, inSpellDocumentWithTag: 0),
               let best = guesses.first,
               !best.contains(" "),
               levenshteinDistance(word.lowercased(), best.lowercased()) <= 2 {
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
            data.autoFixedCount += corrections.count
            save()
        }

        // 3. Native Apple NaturalLanguage (NLTagger) proper-noun capitalization
        result = capitalizeNamedEntities(result)

        return result
    }

    private func capitalizeNamedEntities(_ text: String) -> String {
        guard text.count <= 20_000 else { return text }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        let targetTags: Set<NLTag> = [.personalName, .placeName, .organizationName]

        var edits: [(Range<String.Index>, String)] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, tokenRange in
            if let tag, targetTags.contains(tag) {
                let slice = String(text[tokenRange])
                if let first = slice.first, first.isLowercase, slice.count >= 3 {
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

    /// Automatically learns new replacements & domain terms from user edits
    func learn(original: String, edited: String) {
        guard isEnabled, original != edited else { return }

        let origTokens = tokenizeWords(original)
        let editTokens = tokenizeWords(edited)

        // Same-length alignment catches direct word corrections cleanly without false positives.
        // Require length >= 4 so short pronouns/prepositions (e.g. "он"/"она") are never globally overwritten.
        if origTokens.count == editTokens.count {
            var changed = false
            for (oldWord, newWord) in zip(origTokens, editTokens) {
                if oldWord != newWord, oldWord.count >= 4, newWord.count >= 4 {
                    data.replacements[oldWord.lowercased()] = newWord
                    addTermIfNeeded(newWord)
                    changed = true
                }
            }
            if changed {
                save()
            }
            return
        }

        // Fallback: use CollectionDifference to extract newly introduced terms
        let diff = editTokens.difference(from: origTokens)
        var changed = false
        for change in diff {
            if case .insert(_, let element, _) = change, element.count >= 3 {
                addTermIfNeeded(element)
                changed = true
            }
        }
        if changed {
            save()
        }
    }

    func reset() {
        data = VocabularyData()
        save()
    }

    func openInFinder() {
        save()
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    private func addTermIfNeeded(_ term: String) {
        let cleaned = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 3 else { return }
        if !data.terms.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            data.terms.append(cleaned)
            if data.terms.count > 200 {
                data.terms.removeFirst(data.terms.count - 200)
            }
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(data) {
            try? encoded.write(to: fileURL, options: .atomic)
        }
    }

    private func tokenizeWords(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private func replaceWholeWord(in text: String, target: String, replacement: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: target)
        guard let regex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]) else {
            return text
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let found = nsText.substring(with: match.range)
            let adjusted = matchCase(of: found, to: replacement)
            mutable.replaceCharacters(in: match.range, with: adjusted)
        }
        return mutable as String
    }

    private func matchCase(of source: String, to target: String) -> String {
        guard let first = source.first, let targetFirst = target.first else { return target }
        if first.isUppercase && !targetFirst.isUppercase {
            return targetFirst.uppercased() + target.dropFirst()
        }
        return target
    }

    private func levenshteinDistance(_ a: String, _ b: String) -> Int {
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
