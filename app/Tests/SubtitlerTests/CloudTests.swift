import Foundation
import Security
import Testing
@testable import Subtitler

/// A batch engine for tests: numbers its lines, can run out of quota after some batches.
actor FakeBatchTranslator: BatchTranslating {
    nonisolated let batchSize: Int
    private let quotaAfter: Int?
    private(set) var batches: [[String]] = []
    private(set) var contexts: [[String]] = []
    private(set) var films: [FilmContext] = []
    private(set) var castRequests = 0

    private let delay: Duration

    init(batchSize: Int = 3, quotaAfter: Int? = nil, delay: Duration = .zero) {
        self.batchSize = batchSize
        self.quotaAfter = quotaAfter
        self.delay = delay
    }

    func start() async throws {}
    func stop() async {}
    func translate(_ text: String, from source: String, to target: String, context: [String]) async throws -> String {
        "[\(target)] \(text)"
    }

    private(set) var backgrounds: [String] = []

    func castSheet(dialogue: [String], title: String?, background: String,
                   from source: String, to target: String) async throws -> String {
        castRequests += 1
        backgrounds.append(background)
        return "Line 1 and Line 2 are siblings: casual."
    }

    func translateBatch(_ lines: [String], from source: String, to target: String,
                        context: [String], film: FilmContext) async throws -> [String] {
        if let quotaAfter, batches.count >= quotaAfter { throw CloudError.quotaExhausted("per day") }
        batches.append(lines)
        if delay > .zero { try await Task.sleep(for: delay) }
        contexts.append(context)
        films.append(film)
        return lines.map { "[\(target)] \($0)" }
    }
}

@Suite struct CloudEstimateTests {
    @Test func cuesToBatchesToRequestsToMinutes() {
        // 100 sentences in batches of 30 → 4 batches + the cast sheet; 10 a minute → ≥ 6 s apart.
        let estimate = CloudEstimate(cues: 120, groups: 100, remaining: 100, batchSize: 30,
                                     limits: RateLimits(requestsPerMinute: 10, requestsPerDay: 200))
        #expect(estimate.requests == 5)
        #expect(estimate.seconds.lowerBound == 30) // 5 × 6 s
        #expect(estimate.seconds.upperBound == 50) // 5 × max(7.2, 10) s
        #expect(estimate.dailyShare == 0.025)
        #expect(estimate.durationText == "under a minute")
    }

    @Test func slowLimitsDominate() {
        let estimate = CloudEstimate(cues: 1200, groups: 1000, remaining: 1000, batchSize: 25,
                                     limits: RateLimits(requestsPerMinute: 5))
        #expect(estimate.requests == 41)
        #expect(abs(estimate.seconds.lowerBound - 492) < 0.001) // 41 × 12 s
        #expect(abs(estimate.seconds.upperBound - 590.4) < 0.001) // 41 × 14.4 s
        #expect(estimate.durationText == "about 9–10 min")
        #expect(estimate.dailyShare == nil)
    }

    @Test func cachedSentencesAreNotCounted() {
        #expect(CloudEstimate(cues: 50, groups: 40, remaining: 0, batchSize: 30, limits: nil).requests == 0)
        #expect(CloudEstimate(cues: 50, groups: 40, remaining: 31, batchSize: 30, limits: nil).requests == 3)
    }
}

@Suite struct LLMPromptTests {
    @Test func parsesNumberedReplies() {
        let reply = """
        Here you go:
        1. မင်္ဂလာပါ
        2) ဘယ်သွားမလဲ
        **3.** အိမ်ပြန်မယ်
        """
        #expect(LLMPrompt.parseNumbered(reply, count: 3) == ["မင်္ဂလာပါ", "ဘယ်သွားမလဲ", "အိမ်ပြန်မယ်"])
    }

    @Test func rejectsMissingOrDuplicatedNumbers() {
        #expect(LLMPrompt.parseNumbered("1. a\n3. c", count: 3) == nil)
        #expect(LLMPrompt.parseNumbered("1. a\n1. b\n2. c", count: 2) == nil)
        #expect(LLMPrompt.parseNumbered("1. a\n2.", count: 2) == nil)
    }

    @Test func batchPromptNumbersLinesAndListsNames() {
        let prompt = LLMPrompt.batch(["Hi, Jin.", "Where to?"], context: ["We're late."],
                                     film: FilmContext(names: ["Jin"], cast: "Jin (ဂျင်): Mina's older brother; casual."))
        #expect(prompt.contains("Names in this film (keep them as names): Jin"))
        #expect(prompt.contains("About the characters (use this for how each pair speaks to each other):\nJin (ဂျင်)"))
        let later = LLMPrompt.batch(["Hi."], context: [], film: FilmContext(cast: "x").at(35, of: 100))
        #expect(later.contains("35% of the way into the story"))
        #expect(LLMPrompt.castSystem(from: "ko", to: "my").contains("spoiler-free"))
        #expect(prompt.contains("> We're late."))
        #expect(prompt.hasSuffix("1. Hi, Jin.\n2. Where to?"))
    }

    @Test func systemPromptAsksForSpokenBurmese() {
        let system = LLMPrompt.system(from: "ko", to: "my")
        #expect(system.contains("from Korean into Burmese"))
        #expect(system.contains("colloquial spoken Burmese"))
        #expect(system.contains("Transliterate"))
    }

    @Test func cleansSingleReplies() {
        #expect(LLMPrompt.cleanSingle("\"ဘာလဲ\"") == "ဘာလဲ")
        #expect(LLMPrompt.cleanSingle("Translation: ဘာလဲ\n") == "ဘာလဲ")
    }

    @Test func findsRecurringNames() {
        let lines = ["Jin-woo, wait!", "Where is Jin-woo going?", "Tell Mina I said hi.", "Mina is at home.",
                     "London is far.", "Where are you?", "Where did you go?"]
        let names = NameGlossary.names(in: lines)
        #expect(names.contains("Jin-woo"))
        #expect(names.contains("Mina"))
        #expect(!names.contains("London")) // only once
        #expect(!names.contains("Where")) // only ever starts a sentence
    }
}

@Suite struct CloudHTTPTests {
    @Test func httpOnlyToThisMac() throws {
        try CloudHTTP.validate(URL(string: "https://api.example.com/v1")!)
        try CloudHTTP.validate(URL(string: "http://localhost:11434/v1")!)
        try CloudHTTP.validate(URL(string: "http://127.0.0.1:1234/v1")!)
        #expect(throws: CloudError.self) { try CloudHTTP.validate(URL(string: "http://api.example.com/v1")!) }
        #expect(throws: CloudError.self) { try CloudHTTP.validate(URL(string: "http://192.168.1.5:11434/v1")!) }
        #expect(throws: CloudError.self) { try CloudHTTP.validate(URL(string: "ftp://localhost/v1")!) }
    }

    @Test func refusesRedirectsToAnotherHost() {
        let api = URL(string: "https://api.openai.com/v1/chat/completions")
        #expect(CloudHTTP.allowsRedirect(from: api, to: URL(string: "https://api.openai.com/v1/other")))
        #expect(!CloudHTTP.allowsRedirect(from: api, to: URL(string: "https://evil.example.com/v1/chat/completions")))
        #expect(!CloudHTTP.allowsRedirect(from: api, to: URL(string: "http://api.openai.com/v1/chat/completions")))
        #expect(!CloudHTTP.allowsRedirect(from: api, to: URL(string: "https://api.openai.com:8443/v1")))
    }

    @Test func redactsKeysFromErrors() {
        let key = "sk-test-FAKEKEY0123456789abcdef"
        let message = "Incorrect API key provided: \(key). Also AIzaSyFAKE_fake-FAKE0123456789 and gsk_FAKE12345678 and Bearer abc.def.ghi123"
        let redacted = CloudHTTP.redact(message, secrets: [key])
        #expect(!redacted.contains("FAKE"))
        #expect(!redacted.contains("abc.def"))
        #expect(redacted.contains("Incorrect API key provided: [key]"))
    }

    @Test func rateLimitWaitsUseRetryAfter() async throws {
        let url = URL(string: "https://api.example.com/v1")!
        let replies = Recorder<Int>()
        let send: CloudHTTP.Send = { _ in
            replies.append(1)
            let limited = replies.values.count == 1
            let response = HTTPURLResponse(url: url, statusCode: limited ? 429 : 200, httpVersion: nil,
                                           headerFields: limited ? ["Retry-After": "7"] : [:])!
            return (Data((limited ? #"{"error":{"message":"Rate limit"}}"# : "ok").utf8), response)
        }
        let slept = Recorder<TimeInterval>()
        let events = Recorder<CloudEvent>()
        let started = Date()
        let data = try await CloudHTTP.sendWithRetry(URLRequest(url: url), send: send, secrets: [],
                                                     onEvent: { events.append($0) }, sleep: { slept.append($0) })
        #expect(String(data: data, encoding: .utf8) == "ok")
        #expect(slept.values == [7])
        guard case .waiting(let until) = events.values.first else { Issue.record("no countdown"); return }
        #expect(abs(until.timeIntervalSince(started) - 7) < 1)
        #expect(events.values.last == .requestFinished)
    }

    @Test func dailyQuotaStopsInsteadOfRetrying() async {
        let url = URL(string: "https://api.example.com/v1")!
        let send: CloudHTTP.Send = { _ in
            (Data(#"{"error":{"message":"Quota exceeded for requests per day"}}"#.utf8),
             HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: [:])!)
        }
        await #expect(throws: CloudError.quotaExhausted("Quota exceeded for requests per day")) {
            _ = try await CloudHTTP.sendWithRetry(URLRequest(url: url), send: send, secrets: [], onEvent: { _ in },
                                                  sleep: { _ in })
        }
    }
}

@Suite(.serialized) struct KeychainStoreTests {
    @Test func storesReadsAndDeletesAKey() throws {
        let store = KeychainStore(servicePrefix: "com.syantxhub.subtitler.tests.\(UUID().uuidString).")
        defer { try? store.delete("openai") }
        #expect(store.read("openai") == nil)
        try store.save("sk-test-FAKE-1234", for: "openai")
        #expect(store.read("openai") == "sk-test-FAKE-1234")
        #expect(store.hint("openai") == "••••1234")
        #expect(store.contains("openai"))
        try store.save("sk-test-FAKE-5678", for: "openai") // replace
        #expect(store.read("openai") == "sk-test-FAKE-5678")
        #expect(store.hint("openai") == "••••5678")
        try store.delete("openai")
        #expect(store.read("openai") == nil)
        #expect(!store.contains("openai") && store.hint("openai") == nil)
    }

    /// Every key of a store sits in one Keychain item, so macOS asks once, not once per key.
    @Test func keepsSeveralKeysInOneItem() throws {
        let store = KeychainStore(servicePrefix: "com.syantxhub.subtitler.tests.\(UUID().uuidString).")
        defer { try? store.delete("apiKey"); try? store.delete("password") }
        try store.save("key-FAKE-1111", for: "apiKey")
        try store.save("pw-FAKE-2222", for: "password")
        #expect(store.read("apiKey") == "key-FAKE-1111" && store.read("password") == "pw-FAKE-2222")
        #expect(store.hint("apiKey") == "••••1111" && store.hint("password") == "••••2222")
        let items: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: store.servicePrefix + "password"]
        #expect(SecItemCopyMatching(items as CFDictionary, nil) == errSecItemNotFound)
        try store.delete("apiKey")
        #expect(store.read("password") == "pw-FAKE-2222" && !store.contains("apiKey"))
    }

    /// A key an older build saved as an item of its own is moved into the shared item.
    @Test func movesAKeySavedByAnOlderBuild() throws {
        let store = KeychainStore(servicePrefix: "com.syantxhub.subtitler.tests.\(UUID().uuidString).")
        defer { try? store.delete("openai"); try? store.delete("tmdb") }
        let legacy: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: store.servicePrefix + "openai",
                                     kSecAttrAccount as String: "api-key",
                                     kSecAttrComment as String: "••••9999"]
        var item = legacy
        item[kSecValueData as String] = Data("sk-old-FAKE-9999".utf8)
        #expect(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
        try store.save("tmdb-FAKE-3333", for: "tmdb")
        #expect(store.hint("openai") == "••••9999") // shown before it's ever read
        #expect(store.read("openai") == "sk-old-FAKE-9999")
        #expect(SecItemCopyMatching(legacy as CFDictionary, nil) == errSecItemNotFound)
        KeychainStore.forgetLoaded() // read back from the Keychain, not memory
        #expect(store.read("openai") == "sk-old-FAKE-9999" && store.read("tmdb") == "tmdb-FAKE-3333")
        #expect(store.hint("openai") == "••••9999")
        try store.delete("openai")
        try store.delete("tmdb")
        KeychainStore.forgetLoaded()
        #expect(store.read("openai") == nil && !store.contains("tmdb"))
    }
}

@Suite struct CloudFileRunTests {
    private func cues(_ count: Int) -> [SubtitleCue] {
        (0..<count).map { SubtitleCue(start: Double($0) * 3, end: Double($0) * 3 + 2, text: "Line \($0 + 1).") }
    }

    @Test func batchesWithContext() async throws {
        let translator = FakeBatchTranslator(batchSize: 3)
        let result = try await SubtitleTranslator.translate(cues(7), from: "en", to: "my", with: translator,
                                                            notes: "Line 7 is the boss.") { _ in }
        #expect(result.count == 7)
        #expect(await translator.batches.map(\.count) == [3, 3, 1])
        #expect(await translator.contexts[1] == ["Line 1.", "Line 2.", "Line 3."])
        // One cast-sheet request for the whole file; it and the viewer's notes go with every batch.
        #expect(await translator.castRequests == 1)
        let film = await translator.films[2]
        #expect(film.cast.contains("siblings: casual"))
        #expect(film.position == 6.0 / 7.0) // the third batch starts at sentence 6 of 7
        #expect(film.cast.hasSuffix("From the viewer (trust this over the above):\nLine 7 is the boss."))
    }

    @Test func aSeekDuringABatchMovesTheNextBatchThere() async throws {
        let cues = (0..<40).map { SubtitleCue(start: Double($0) * 3, end: Double($0) * 3 + 2, text: "Line \($0 + 1).") }
        let sentences = SubtitleSentences(cues: cues)
        let translator = FakeBatchTranslator(batchSize: 3, delay: .milliseconds(150))
        let sync = SyncTranslations(cues: cues, sentences: sentences, translator: translator, source: "en", target: "my")
        await sync.prefetch(cues: [0, 1, 2])
        try await Task.sleep(for: .milliseconds(50)) // the first batch is running
        await sync.prefetch(cues: [30, 31, 32])        // the viewer skipped ahead
        // Wait for the second batch (generously: tests run in parallel).
        for _ in 0..<100 where await translator.batches.count < 2 { try await Task.sleep(for: .milliseconds(30)) }
        let batches = await translator.batches
        #expect(batches.dropFirst().first?.first == "Line 31.", "batches: \(batches)")
    }

    @Test func castRequestSamplesALongScript() {
        let dialogue = (1...5000).map { "Line number \($0) of a long film." }
        let request = LLMPrompt.castRequest(dialogue, maxCharacters: 2000)
        #expect(request.count < 2600)
        #expect(request.contains("(a sample)"))
        #expect(request.contains("Line number 1 of"))
        #expect(!LLMPrompt.castRequest(["Hi.", "Bye."]).contains("sample"))
        #expect(LLMPrompt.castRequest(["Hi."], title: "Parasite (2019)").hasPrefix("These subtitles are from: Parasite (2019)"))
    }

    @Test func titleFromTheFileName() {
        func title(_ name: String) -> String? { FilmTitle.from(URL(fileURLWithPath: "/tmp/" + name)) }
        #expect(title("Parasite (2019).ko.srt") == "Parasite (2019)")
        #expect(title("Breaking Bad S01E01.en.srt") == "Breaking Bad S01E01")
        #expect(title("Breaking.Bad.S01E01.720p.HDTV.x264-BiA.srt") == "Breaking Bad S01E01")
        #expect(title("Squid_Game_2021_WEB-DL_1080p.kor.srt") == "Squid Game 2021")
        #expect(title("x.srt") == nil)
    }

    @Test func quotaStopSavesPartialAndNextRunResumes() async throws {
        let folder = try makeTemporaryDirectory()
        let input = folder.appendingPathComponent("Movie.en.srt")
        let cues = cues(8)
        try SubtitleFile.srt(cues).write(to: input, atomically: true, encoding: .utf8)

        // First run: two batches of 3, then the daily limit.
        var partial: SubtitleTranslator.Stopped?
        do {
            _ = try await SubtitleTranslator.translate(cues, from: "en", to: "my",
                                                       with: FakeBatchTranslator(batchSize: 3, quotaAfter: 2)) { _ in }
        } catch let stopped as SubtitleTranslator.Stopped {
            partial = stopped
        }
        let stopped = try #require(partial)
        #expect(stopped.translated == 6 && stopped.total == 8)
        if case CloudError.quotaExhausted = stopped.underlying {} else { Issue.record("expected quota") }
        let cache = SubtitleFile.translationURL(for: input, target: "my")
        try SubtitleFile.srt(stopped.cues).write(to: cache, atomically: true, encoding: .utf8)

        // Next run: only the last two sentences are sent.
        let sentences = SubtitleSentences(cues: cues)
        let existing = SyncTranslations.existingTranslations(for: input, cues: cues, sentences: sentences, target: "my")
        #expect(existing.count == 6)
        let estimate = CloudEstimate(cues: 8, groups: 8, remaining: 8 - existing.count, batchSize: 3, limits: nil)
        #expect(estimate.requests == 2) // one batch + the cast sheet
        let translator = FakeBatchTranslator(batchSize: 3)
        let result = try await SubtitleTranslator.translate(cues, from: "en", to: "my", with: translator,
                                                            existing: existing) { _ in }
        #expect(await translator.batches == [["Line 7.", "Line 8."]])
        #expect(result.map(\.text) == cues.map { "[my] \($0.text)" })
    }
}

@Suite struct CloudAdapterTests {
    private let key = "sk-test-FAKE-0000-1234"
    private let prompt = CloudAdapter.Prompt(system: "rules", user: "1. Hi", maxTokens: 100)

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    private func expectKeyOnlyInHeader(_ request: URLRequest, header: String, value: String) {
        #expect(request.value(forHTTPHeaderField: header) == value)
        #expect(!(request.url?.absoluteString.contains(key) ?? true))
        #expect(!String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(key))
    }

    @Test func openAIChatCompletions() throws {
        let provider = CloudProvider.openAI
        let request = try CloudAdapter.request(provider: provider, model: "gpt-6-luna", baseURL: provider.baseURL!,
                                               key: key, prompt: prompt)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        expectKeyOnlyInHeader(request, header: "Authorization", value: "Bearer \(key)")
        let json = try body(request)
        #expect(json["model"] as? String == "gpt-6-luna")
        #expect(json["max_completion_tokens"] as? Int == 100)
        #expect(json["max_tokens"] == nil)
        #expect(json["reasoning_effort"] as? String == "none")
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "rules"], ["role": "user", "content": "1. Hi"]])
    }

    @Test func openAIReasoningModelsGetNoTemperature() throws {
        let request = try CloudAdapter.request(provider: .openAI, model: "gpt-6-astra", baseURL: CloudProvider.openAI.baseURL!,
                                               key: key, prompt: prompt)
        #expect(try body(request)["temperature"] == nil)
    }

    @Test func anthropicMessages() throws {
        let provider = CloudProvider.anthropic
        let request = try CloudAdapter.request(provider: provider, model: "claude-sonnet-5", baseURL: provider.baseURL!,
                                               key: key, prompt: prompt)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        expectKeyOnlyInHeader(request, header: "x-api-key", value: key)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let json = try body(request)
        #expect(json["system"] as? String == "rules")
        #expect(json["max_tokens"] as? Int == 100)
        #expect(json["temperature"] == nil)
    }

    @Test func geminiGenerateContentWithTheKeyInAHeader() throws {
        let provider = CloudProvider.gemini
        let request = try CloudAdapter.request(provider: provider, model: "gemini-3.5-flash-lite", baseURL: provider.baseURL!,
                                               key: key, prompt: prompt)
        #expect(request.url?.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")
        #expect(request.url?.query == nil) // no ?key=
        expectKeyOnlyInHeader(request, header: "x-goog-api-key", value: key)
        let json = try body(request)
        let config = try #require(json["generationConfig"] as? [String: Any])
        #expect(config["maxOutputTokens"] as? Int == 100)
        #expect(((json["systemInstruction"] as? [String: Any])?["parts"] as? [[String: String]]) == [["text": "rules"]])
    }

    @Test func providerSpecifics() throws {
        let deepSeek = try body(CloudAdapter.request(provider: .deepSeek, model: "deepseek-flash",
                                                     baseURL: CloudProvider.deepSeek.baseURL!, key: key, prompt: prompt))
        #expect((deepSeek["thinking"] as? [String: String]) == ["type": "disabled"])
        #expect(deepSeek["max_tokens"] as? Int == 100)
        let groq = try CloudAdapter.request(provider: .groq, model: "openai/gpt-oss-120b",
                                            baseURL: CloudProvider.groq.baseURL!, key: key, prompt: prompt)
        #expect(groq.url?.absoluteString == "https://api.groq.com/openai/v1/chat/completions")
        #expect(try body(groq)["max_completion_tokens"] as? Int == 100)
        let openRouter = try CloudAdapter.request(provider: .openRouter, model: "google/gemma-4-31b-it:free",
                                                  baseURL: CloudProvider.openRouter.baseURL!, key: key, prompt: prompt)
        #expect(openRouter.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(openRouter.value(forHTTPHeaderField: "X-OpenRouter-Title") == "Subtitler")
    }

    @Test func customLocalServerNeedsNoKeyButMustBeLocalForHTTP() throws {
        let local = try CloudAdapter.request(provider: .custom, model: "gemma3", baseURL: URL(string: "http://localhost:11434/v1")!,
                                             key: nil, prompt: prompt)
        #expect(local.url?.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(local.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(throws: CloudError.self) {
            _ = try CloudAdapter.request(provider: .custom, model: "x", baseURL: URL(string: "http://example.com/v1")!,
                                         key: key, prompt: prompt)
        }
    }

    @Test func readsEachReplyFormat() throws {
        #expect(try CloudAdapter.text(style: .openAIChat, from: Data(#"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}]}"#.utf8)) == "ok")
        #expect(try CloudAdapter.text(style: .openAIChat, from: Data("\n\n{\"choices\":[{\"message\":{\"content\":\"queued\"}}]}".utf8)) == "queued")
        #expect(try CloudAdapter.text(style: .anthropic, from: Data(#"{"content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"ok"}]}"#.utf8)) == "ok")
        #expect(try CloudAdapter.text(style: .gemini, from: Data(#"{"candidates":[{"content":{"parts":[{"text":"hm","thought":true},{"text":"ok"}]}}]}"#.utf8)) == "ok")
        #expect(throws: CloudError.self) {
            _ = try CloudAdapter.text(style: .openAIChat, from: Data(#"{"choices":[{"message":{"content":""},"finish_reason":"error"}]}"#.utf8))
        }
    }
}

@Suite struct CloudTranslatorTests {
    private func reply(_ text: String) -> Data {
        let json = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]])
        return json
    }

    @Test func splitsABatchWhoseReplyDoesNotLineUp() async throws {
        let sent = Recorder<String>()
        let secrets = MemorySecretStore(["groq": "gsk_FAKE0000"])
        let translator = CloudTranslator(provider: .groq, model: "openai/gpt-oss-20b", baseURL: CloudProvider.groq.baseURL!,
                                         secrets: secrets) { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let user = ((body["messages"] as! [[String: String]])[1])["content"]!
            sent.append(user)
            let url = request.url!
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])!
            // The 3-line batch comes back with a line missing; halves are answered properly.
            if user.contains("Translate these 3 lines") { return (self.reply("1. a\n2. b"), ok) }
            if user.contains("Translate these 2 lines") { return (self.reply("1. B\n2. C"), ok) }
            return (self.reply("A"), ok)
        }
        let result = try await translator.translateBatch(["one", "two", "three"], from: "en", to: "my", context: [], film: FilmContext())
        #expect(result == ["A", "B", "C"])
        #expect(sent.values.count == 3)
    }

    /// A word explained while a batch waits for its turn still keeps to the rate limit.
    @Test func requestsArrivingTogetherAreStillSpacedOut() async throws {
        let times = Recorder<Date>()
        let translator = CloudTranslator(provider: .groq, model: "openai/gpt-oss-20b", baseURL: CloudProvider.groq.baseURL!,
                                         secrets: MemorySecretStore(["groq": "gsk_FAKE0000"]),
                                         limits: RateLimits(requestsPerMinute: 300)) { request in // 0.2 s apart
            times.append(Date())
            return (self.reply("ok"), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        }
        async let first = translator.translate("one", from: "en", to: "my", context: [])
        async let second = translator.explain("one", in: "one two", from: "en", to: "my")
        async let third = translator.translate("two", from: "en", to: "my", context: [])
        _ = try await (first, second, third)
        let sorted = times.values.sorted()
        #expect(sorted.count == 3)
        for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(b.timeIntervalSince(a) > 0.18) }
    }

    @Test func refusesToStartWithoutAKey() async {
        let translator = CloudTranslator(provider: .openAI, model: "gpt-6-luna", baseURL: CloudProvider.openAI.baseURL!,
                                         secrets: MemorySecretStore())
        await #expect(throws: CloudError.missingKey("OpenAI")) { try await translator.start() }
    }

    @Test func factoryPicksTheCloudEngine() throws {
        let defaults = makeDefaults()
        let secrets = MemorySecretStore(["openrouter": "sk-or-FAKE"])
        #expect(try TranslatorFactory.make(selection: "cloud:openrouter", defaults: defaults, secrets: secrets) is CloudTranslator)
        #expect(throws: TranslatorSelectionError.self) {
            try TranslatorFactory.make(selection: "cloud:openai", defaults: defaults, secrets: secrets) // no key
        }
        CloudConfig(defaults: defaults).customBaseURL = "http://localhost:11434/v1"
        CloudConfig(defaults: defaults).setModel("gemma3", for: .custom)
        #expect(try TranslatorFactory.make(selection: "cloud:custom", defaults: defaults, secrets: secrets) is CloudTranslator)
        #expect(try TranslatorFactory.make(selection: "off", defaults: defaults, secrets: secrets) is PassthroughTranslator)
    }
}
