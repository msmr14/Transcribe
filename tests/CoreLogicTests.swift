import Foundation
import CoreMedia

private var failures = 0
private var checks = 0

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    checks += 1
    if !condition() {
        failures += 1
        fputs("FAIL (line \(line)): \(message)\n", stderr)
    }
}

private func runURLTests() {
    expect((try? AIManager.validatedBaseURL("https://api.openai.com/v1"))?.absoluteString == "https://api.openai.com/v1", "valid HTTPS URL")
    expect((try? AIManager.validatedBaseURL("https://api.openai.com/v1/chat/completions"))?.absoluteString == "https://api.openai.com/v1", "strip /chat/completions")
    expect((try? AIManager.validatedBaseURL("https://api.anthropic.com/v1/messages/"))?.absoluteString == "https://api.anthropic.com/v1", "strip /messages/")
    expect((try? AIManager.validatedBaseURL("http://127.0.0.1:11434/v1")) != nil, "allow loopback HTTP 127.0.0.1")
    expect((try? AIManager.validatedBaseURL("http://localhost:1234/v1")) != nil, "allow loopback HTTP localhost")
    expect((try? AIManager.validatedBaseURL("http://[::1]:11434/v1")) != nil, "allow loopback HTTP ::1")
    expect((try? AIManager.validatedBaseURL("http://example.com/v1")) == nil, "reject non-loopback HTTP")
    expect((try? AIManager.validatedBaseURL("https://user:pass@api.openai.com/v1")) == nil, "reject embedded credentials")
    expect((try? AIManager.validatedBaseURL("https://api.openai.com/v1?key=abc")) == nil, "reject query string")
    expect((try? AIManager.validatedBaseURL("ftp://api.openai.com/v1")) == nil, "reject ftp scheme")
}

private func runAITextTests() {
    expect(AIManager.isValidModel("gpt-4o-mini"), "valid model")
    expect(!AIManager.isValidModel("   "), "reject blank model")
    expect(!AIManager.isValidModel("bad model"), "reject whitespace in model")

    expect(AIManager.countSentences("Компания Альфа поставит 200 серверов за 3 млн. руб.") == 1, "abbreviations count as 1 sentence")
    expect(AIManager.countSentences("Revenue grew 2.5 percent in Q3.") == 1, "decimal stays 1 sentence")
    expect(AIManager.countSentences("First sentence. Second sentence.") == 2, "two sentences")
    expect(AIManager.countSentences("One. Two. Three.") == 3, "three sentences")

    let fenced = "<transcript>\nПривет мир.\n</transcript>"
    expect(AIManager.sanitizedPolishedChunk(fenced, original: "Привет мир.") == "Привет мир.", "strip <transcript> delimiters")
    expect(AIManager.sanitizedPolishedChunk("I cannot help with that.", original: "Hello world.") == nil, "reject refusal")
    expect(AIManager.sanitizedPolishedChunk("Short", original: String(repeating: "a", count: 200)) == nil, "reject drastic truncation")

    let chunks = AIManager.makeChunks(from: String(repeating: "Первое предложение. ", count: 600))
    expect(chunks.count >= 2 && chunks.count <= 40, "chunks split cleanly")

    let longText = String(repeating: "Обычный текст без абзацев. ", count: 3000)
    let source = AIManager.summarySource(from: longText)
    expect(source.count <= 49_000, "summarySource bounded")
}

private func runParserTests() {
    let anth = #"{"content":[{"type":"thinking","text":"secret thought"},{"type":"text","text":"Clean output."}],"stop_reason":"end_turn"}"#.data(using: .utf8)!
    if let parsed = AIManager.parseAnthropic(anth) {
        expect(parsed.text == "Clean output.", "anthropic ignores thinking blocks")
        expect(!parsed.truncated, "anthropic end_turn not truncated")
    } else {
        expect(false, "anthropic parsed")
    }

    let anthTrunc = #"{"content":[{"type":"text","text":"Cut off"}],"stop_reason":"max_tokens"}"#.data(using: .utf8)!
    expect(AIManager.parseAnthropic(anthTrunc)?.truncated == true, "anthropic max_tokens flagged truncated")

    let oai = #"{"choices":[{"message":{"content":"Hi"},"finish_reason":"length"}]}"#.data(using: .utf8)!
    expect(AIManager.parseNonStreamingOpenAI(oai)?.truncated == true, "openai length flagged truncated")

    let sse = #"{"choices":[{"delta":{"content":"chunk1"},"finish_reason":null}]}"#.data(using: .utf8)!
    expect(AIManager.parseSSEPayload(sse).text == "chunk1", "sse delta parsed")
}

private func runHistoryKeyAndVersionTests() {
    let preview = TranscriptionHistoryItem.makePreview(from: "  Line 1\n\n\tLine 2   Line 3  ")
    expect(preview == "Line 1 Line 2 Line 3", "preview collapses whitespace")

    let longPreview = TranscriptionHistoryItem.makePreview(from: String(repeating: "word ", count: 500))
    expect(longPreview.count <= 240, "preview capped at 240 chars")

    expect(SystemKeychainStore.isValidKeyFormat("sk-test-12345"), "valid key format")
    expect(!SystemKeychainStore.isValidKeyFormat(""), "reject empty key")
    expect(!SystemKeychainStore.isValidKeyFormat("sk test"), "reject space in key")

    expect(UpdateChecker.isNewer(remote: "v2.0.1", current: "2.0.0"), "semver patch newer")
    expect(UpdateChecker.isNewer(remote: "2.1.0", current: "2.0.9"), "semver minor newer")
    expect(!UpdateChecker.isNewer(remote: "v2.0.0", current: "2.0.0"), "semver equal not newer")
    expect(!UpdateChecker.isNewer(remote: "1.9.9", current: "2.0.0"), "semver older not newer")

    let r1 = CMTimeRange(start: CMTime(seconds: 0, preferredTimescale: 1000), duration: CMTime(seconds: 2.5, preferredTimescale: 1000))
    let r2 = CMTimeRange(start: CMTime(seconds: 65.125, preferredTimescale: 1000), duration: CMTime(seconds: 3.0, preferredTimescale: 1000))
    let srt = NativeSpeechService.formatSRT([(r1, "First line"), (r2, "Second line")])
    expect(srt.contains("1\n00:00:00,000 --> 00:00:02,500\nFirst line"), "SRT cue 1 formatted")
    expect(srt.contains("2\n00:01:05,125 --> 00:01:08,125\nSecond line"), "SRT cue 2 formatted")
}

@main
struct CoreLogicTestsMain {
    static func main() {
        runURLTests()
        runAITextTests()
        runParserTests()
        runHistoryKeyAndVersionTests()
        if failures == 0 {
            print("SWIFT_CORE_TESTS_OK (\(checks) checks)")
        } else {
            fputs("SWIFT_CORE_TESTS_FAILED (\(failures)/\(checks))\n", stderr)
            exit(1)
        }
    }
}
