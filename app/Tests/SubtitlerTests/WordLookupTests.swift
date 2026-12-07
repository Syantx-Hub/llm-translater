import Foundation
import Testing
@testable import Subtitler

@Suite struct WordLookupTests {
    @Test func splitsALineIntoWords() {
        let line = "Ich ging gestern nach Hause."
        let words = WordDictionary.words(in: line, language: "de").map { String(line[$0]) }
        #expect(words == ["Ich", "ging", "gestern", "nach", "Hause"])
    }

    @Test func findsTheDictionaryForm() {
        let line = "I was waiting for you."
        let range = line.range(of: "waiting")!
        #expect(WordDictionary.lemma(of: range, in: line, language: "en") == "wait")
        // Already in its dictionary form: nothing to add.
        let you = line.range(of: "you")!
        #expect(WordDictionary.lemma(of: you, in: line, language: "en") == nil)
    }

    @Test func germanDictionaryForm() {
        let line = "Ich ging gestern nach Hause."
        #expect(WordDictionary.lemma(of: line.range(of: "ging")!, in: line, language: "de") == "gehen")
    }

    @Test func cleansMarkdownFromExplanations() {
        #expect(WordPrompt.clean("  **gehen**: to go\n") == "gehen: to go")
    }

    @Test @MainActor func aLateExplanationOfAnOtherWordIsDropped() async throws {
        let lookup = WordLookup()
        let line = "Ich ging nach Hause."
        lookup.show(line.range(of: "ging")!, in: line, language: "de")
        let slow = SlowExplainer()
        lookup.explain(with: slow, to: "en")
        #expect(lookup.explanation == .working)
        lookup.show(line.range(of: "Hause")!, in: line, language: "de")
        await slow.finish()
        try await Task.sleep(for: .milliseconds(50))
        #expect(lookup.explanation == .none)
        #expect(lookup.entry?.word == "Hause")
    }

    @Test func aWrongLanguageGivesNoDictionaryForm() {
        let line = "Ich ging nach Hause."
        #expect(WordDictionary.lemma(of: line.range(of: "ging")!, in: line, language: "en") == nil)
    }

    @Test @MainActor func reopeningTheSameWordDropsTheOldExplanation() async throws {
        let lookup = WordLookup()
        let line = "Ich ging nach Hause."
        lookup.show(line.range(of: "ging")!, in: line, language: "de")
        let slow = SlowExplainer()
        lookup.explain(with: slow, to: "en")
        lookup.close()
        lookup.show(line.range(of: "ging")!, in: line, language: "de")
        await slow.finish()
        try await Task.sleep(for: .milliseconds(50))
        #expect(lookup.explanation == .none)
    }

    @Test @MainActor func showsTheExplanation() async throws {
        let lookup = WordLookup()
        let line = "Ich ging nach Hause."
        lookup.show(line.range(of: "ging")!, in: line, language: "de")
        let slow = SlowExplainer()
        lookup.explain(with: slow, to: "en")
        await slow.finish()
        try await Task.sleep(for: .milliseconds(50))
        #expect(lookup.explanation == .done("went (gehen)"))
    }
}

/// Answers only when told to, so a test can change the word meanwhile.
private actor SlowExplainer: WordExplaining {
    private var waiting: CheckedContinuation<Void, Never>?
    private var finished = false

    func explain(_ word: String, in sentence: String, from source: String, to target: String) async throws -> String {
        if !finished { await withCheckedContinuation { waiting = $0 } }
        return "**went** (gehen)"
    }

    func finish() {
        finished = true
        waiting?.resume()
        waiting = nil
    }
}

/// With a real Gemma file: `GEMMA_GGUF=/path/to/gemma.gguf swift test --filter GemmaExplains`
/// (`GEMMA_TARGET=my` to read it in Burmese).
@Suite struct GemmaExplainsTests {
    static let path = ProcessInfo.processInfo.environment["GEMMA_GGUF"]

    @Test(.enabled(if: path != nil)) func explainsAGermanWord() async throws {
        let gemma = LocalLLMTranslator(modelPath: Self.path!)
        try await gemma.start()
        let target = ProcessInfo.processInfo.environment["GEMMA_TARGET"] ?? "en"
        let reply = try await gemma.explain("ging", in: "Ich ging gestern nach Hause.", from: "de", to: target)
        await gemma.stop()
        print("explanation:\n\(reply)")
        // The panel shows the dictionary form itself; in English the model reliably adds it.
        if target == "en" { #expect(reply.lowercased().contains("gehen")) }
        #expect(!reply.isEmpty)
        #expect(reply.split(separator: "\n").count <= 3)
    }
}
