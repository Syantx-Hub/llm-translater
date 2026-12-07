import AppKit
import CoreServices
import NaturalLanguage

/// A translator that can also say what one word means in its sentence (Gemma, cloud LLMs).
protocol WordExplaining: Sendable {
    func explain(_ word: String, in sentence: String, from source: String, to target: String) async throws -> String
}

enum WordPrompt {
    static func system(from source: String, to target: String) -> String {
        "You help someone learn \(Languages.name(source)). Reply in \(Languages.name(target)) only, "
            + "in at most 3 short lines, plain text, no markdown."
    }

    static func user(word: String, sentence: String, to target: String) -> String {
        // Said again last: small models otherwise answer in the sentence's language.
        "Sentence: \(sentence)\nWord: \(word)\n"
            + "Give the word's dictionary form, what it means in this sentence, "
            + "and one grammar note if useful (tense, case, separable verb, politeness). "
            + "Write your answer in \(Languages.name(target))."
    }

    /// Small models still add "**" now and then.
    static func clean(_ reply: String) -> String {
        reply.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Offline word help from what macOS already has: word splitting and dictionary forms
/// (Natural Language), and the dictionaries turned on in the Dictionary app.
enum WordDictionary {
    /// The words of a line, for any language macOS can split (including Chinese, Japanese, Thai).
    static func words(in text: String, language: String) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        tokenizer.setLanguage(NLLanguage(rawValue: language))
        return tokenizer.tokens(for: text.startIndex..<text.endIndex)
    }

    /// "ging" → "gehen". Nil when macOS has no dictionary forms for the language, or the
    /// word is already in that form.
    static func lemma(of range: Range<String.Index>, in sentence: String, language: String) -> String? {
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = sentence
        tagger.setLanguage(NLLanguage(rawValue: language), range: sentence.startIndex..<sentence.endIndex)
        let (tag, _) = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma)
        guard let lemma = tag?.rawValue, !lemma.isEmpty,
              lemma.compare(String(sentence[range]), options: .caseInsensitive) != .orderedSame else { return nil }
        return lemma
    }

    /// The entry from the first Dictionary-app dictionary that has the word.
    static func definition(of word: String) -> String? {
        let text = word as NSString
        guard text.length > 0,
              let found = DCSCopyTextDefinition(nil, text, CFRange(location: 0, length: text.length)) else { return nil }
        return found.takeRetainedValue() as String
    }

    static func openInDictionary(_ word: String) {
        guard let encoded = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "dict://\(encoded)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Where more dictionaries are turned on (Dictionary › Settings).
    static func openDictionaryApp() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Dictionary.app"))
    }
}

/// The word picked in the Transcript window: its dictionary entry, and on request what it
/// means in its sentence.
@MainActor
final class WordLookup: ObservableObject {
    struct Entry: Equatable {
        let word: String
        let sentence: String
        let language: String
        let lemma: String?
        let definition: String?
    }

    enum Explanation: Equatable {
        case none, working, done(String), failed(String)
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var explanation = Explanation.none
    private var task: Task<Void, Never>?

    func show(_ range: Range<String.Index>, in sentence: String, language: String) {
        task?.cancel()
        explanation = .none
        let word = String(sentence[range])
        let lemma = WordDictionary.lemma(of: range, in: sentence, language: language)
        let definition = lemma.flatMap(WordDictionary.definition) ?? WordDictionary.definition(of: word)
        entry = Entry(word: word, sentence: sentence, language: language, lemma: lemma, definition: definition)
    }

    func explain(with explainer: WordExplaining, to target: String) {
        guard let entry else { return }
        task?.cancel()
        explanation = .working
        task = Task {
            let result: Explanation
            do {
                let text = try await explainer.explain(entry.word, in: entry.sentence, from: entry.language, to: target)
                result = .done(WordPrompt.clean(text))
            } catch {
                result = .failed(error.localizedDescription)
            }
            // A newer word, or the panel closed, while this one was being explained.
            guard !Task.isCancelled, self.entry == entry else { return }
            explanation = result
        }
    }

    func close() {
        task?.cancel()
        task = nil
        entry = nil
        explanation = .none
    }

    /// Fills the panel for screenshots.
    func preview(word: String, sentence: String, language: String, explanation text: String) {
        guard let range = sentence.range(of: word) else { return }
        show(range, in: sentence, language: language)
        explanation = .done(text)
    }
}

extension LocalLLMTranslator: WordExplaining {
    func explain(_ word: String, in sentence: String, from source: String, to target: String) async throws -> String {
        let prompt = LocalLLMPrompt.gemma(system: WordPrompt.system(from: source, to: target), turns: [],
                                          user: WordPrompt.user(word: word, sentence: sentence, to: target))
        // Up to 3 lines of any script (the word itself may be quoted), never a "<" turn marker.
        // Room for 3 full lines even in scripts that take a token or more per letter (Burmese).
        return try generate(prompt, grammar: "root ::= line (\"\\n\" line){0,2}\nline ::= [^\\n< ] [^\\n<]{0,199}\n",
                            maxTokens: 480)
    }
}

extension CloudTranslator: WordExplaining {
    func explain(_ word: String, in sentence: String, from source: String, to target: String) async throws -> String {
        try await complete(CloudAdapter.Prompt(system: WordPrompt.system(from: source, to: target),
                                               user: WordPrompt.user(word: word, sentence: sentence, to: target), maxTokens: 2048))
    }
}
