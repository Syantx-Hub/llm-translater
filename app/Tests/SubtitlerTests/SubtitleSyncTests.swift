import Foundation
import Testing
@testable import Subtitler

@Suite struct SubtitleSyncTests {
    private let cues = [
        SubtitleCue(start: 60, end: 62, text: "Where have you been all night?"),
        SubtitleCue(start: 63, end: 66, text: "I was waiting for you\nat the station for two hours."),
        SubtitleCue(start: 67, end: 69, text: "<i>Nobody answered the phone.</i>"),
        SubtitleCue(start: 300, end: 303, text: "Don't worry, my brother will drive us home."),
        SubtitleCue(start: 304, end: 306, text: "We have to leave before the rain starts."),
    ]
    private let t0 = Date(timeIntervalSinceReferenceDate: 10_000)

    /// When the video is at `videoTime`, the wall clock reads this.
    private func wall(_ videoTime: TimeInterval, anchor: Date) -> Date { anchor.addingTimeInterval(videoTime) }

    @Test func oneLongClearLineSyncs() throws {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        #expect(sync.status(at: t0) == .searching)
        sync.observe("I was waiting for you at the station for two hours", speechEndedAt: wall(66, anchor: t0))
        let time = try #require(sync.videoTime(at: wall(70, anchor: t0)))
        #expect(abs(time - 70) < 0.01)
    }

    @Test func anchorsOnTheStartWhenCueEndsArePadded() throws {
        // The cue ends 1.2 s after the words (reading-time padding) and the detector noticed
        // the end 0.4 s late; the start of speech still lines up with the cue's start.
        let padded = [SubtitleCue(start: 63, end: 67.2, text: "I was waiting for you\nat the station for two hours.")]
        let sync = SubtitleSync(cues: padded, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours",
                     spoken: SpokenSpan(start: wall(63, anchor: t0), end: wall(66.4, anchor: t0)))
        #expect(sync.lastObservation?.usedStart == true)
        let time = try #require(sync.videoTime(at: wall(70, anchor: t0)))
        #expect(abs(time - 70) < 0.01) // end-based would be 0.8 s early
    }

    @Test func eachEngineHasItsMeasuredBiasRemoved() throws {
        let line = "I was waiting for you at the station for two hours"
        // Silero noticed the start 0.39 s late: the clock still lands on time.
        let whisper = SubtitleSync(cues: cues)
        whisper.observe(line, spoken: SpokenSpan(start: wall(63.39, anchor: t0), end: wall(66, anchor: t0)))
        #expect(abs(try #require(whisper.videoTime(at: wall(70, anchor: t0))) - 70) < 0.01)
        // Apple's range began 0.84 s early.
        let apple = SubtitleSync(cues: cues)
        apple.observe(line, spoken: SpokenSpan(start: wall(62.16, anchor: t0), end: wall(66, anchor: t0), source: .appleSpeech))
        #expect(abs(try #require(apple.videoTime(at: wall(70, anchor: t0))) - 70) < 0.01)
    }

    @Test func fallsBackToTheEndWhenTheLineStartsMidCue() throws {
        // Heard only the second half of the cue: its start isn't the cue's start.
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("at the station for two hours",
                     spoken: SpokenSpan(start: wall(64.5, anchor: t0), end: wall(66, anchor: t0)))
        sync.observe("Nobody answered the phone",
                     spoken: SpokenSpan(start: wall(67, anchor: t0), end: wall(69, anchor: t0)))
        #expect(sync.isSynced)
        let time = try #require(sync.videoTime(at: wall(70, anchor: t0)))
        #expect(abs(time - 70) < 0.05)
    }

    @Test func noRealOnsetUsesTheEnd() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours",
                     spoken: SpokenSpan(start: nil, end: wall(66, anchor: t0)))
        #expect(sync.lastObservation?.usedStart == false)
        #expect(sync.lastObservation?.endAnchor == t0)
    }

    @Test func weakMatchesNeedASecondOpinion() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        // Partly misheard: close enough to match, not enough to trust alone.
        sync.observe("I was waiting at the station", speechEndedAt: wall(66, anchor: t0))
        #expect(!sync.isSynced)
        // A second, agreeing line confirms the position.
        sync.observe("Nobody answered phone", speechEndedAt: wall(69, anchor: t0))
        #expect(sync.isSynced)
    }

    @Test func disagreeingWeakMatchesDontSync() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting at the station", speechEndedAt: wall(66, anchor: t0))
        sync.observe("No buddy answer the fun", speechEndedAt: wall(69, anchor: t0.addingTimeInterval(40)))
        #expect(!sync.isSynced)
    }

    @Test func oneShortLineSyncsWhenNothingElseInTheFileIsLikeIt() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        // 19 characters: too short for the old "strong" rule, but unique in the file.
        sync.observe("Nobody answered the phone", speechEndedAt: wall(69, anchor: t0))
        #expect(sync.isSynced)
    }

    @Test func aLineFoundInSeveralPlacesWaitsForASecond() {
        let repeated = [
            SubtitleCue(start: 10, end: 12, text: "Where are you going?"),
            SubtitleCue(start: 20, end: 23, text: "I told you already."),
            SubtitleCue(start: 500, end: 502, text: "Where are you going?"),
        ]
        let sync = SubtitleSync(cues: repeated, bias: .zero)
        sync.observe("Where are you going?", speechEndedAt: wall(12, anchor: t0))
        #expect(!sync.isSynced)
    }

    @Test func aSeekMovesTheClockOnTheFirstUniqueLine() throws {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours", speechEndedAt: wall(66, anchor: t0))
        // The viewer skips ahead 3 minutes: one clear line there is enough.
        let skipped = t0.addingTimeInterval(-180)
        sync.observe("We have to leave before the rain starts", speechEndedAt: wall(306, anchor: skipped))
        let time = try #require(sync.videoTime(at: wall(310, anchor: skipped)))
        #expect(abs(time - 310) < 0.01)
    }

    @Test func wordsSoFarLockTheClockBeforeTheLineEnds() throws {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        // Two seconds into "I was waiting for you at the station for two hours."
        sync.observePartial("I was waiting for you at the", spoken: SpokenSpan(start: wall(63, anchor: t0), end: wall(65, anchor: t0)))
        let time = try #require(sync.videoTime(at: wall(65, anchor: t0)))
        #expect(abs(time - 65) < 0.01)
    }

    @Test func oneLineIsNeverItsOwnSecondWitness() {
        let repeated = [
            SubtitleCue(start: 10, end: 13, text: "You're a jerk, Thom, and you know it."),
            SubtitleCue(start: 500, end: 503, text: "You're a jerk, Thom, and you know it."),
            SubtitleCue(start: 520, end: 523, text: "Look Celia, we have to follow our passions."),
        ]
        let sync = SubtitleSync(cues: repeated, bias: .zero)
        let start = wall(10, anchor: t0)
        // The words so far and then the whole line: one utterance, in two places at once.
        sync.observePartial("You're a jerk, Thom", spoken: SpokenSpan(start: start, end: start.addingTimeInterval(1.5)))
        sync.observe("You're a jerk, Thom, and you know it.", spoken: SpokenSpan(start: start, end: wall(13, anchor: t0)))
        #expect(!sync.isSynced)
    }

    @Test func twoLinesAgreeingLockTheClock() throws {
        let repeated = [
            SubtitleCue(start: 10, end: 13, text: "You're a jerk, Thom, and you know it."),
            SubtitleCue(start: 14, end: 17, text: "Look Celia, we have to follow our passions."),
            SubtitleCue(start: 500, end: 503, text: "You're a jerk, Thom, and you know it."),
            SubtitleCue(start: 504, end: 507, text: "Look Celia, we have to follow our passions."),
        ]
        let sync = SubtitleSync(cues: repeated, bias: .zero)
        sync.observe("You're a jerk, Thom, and you know it.", spoken: SpokenSpan(start: wall(10, anchor: t0), end: wall(13, anchor: t0)))
        sync.observePartial("Look Celia, we have", spoken: SpokenSpan(start: wall(14, anchor: t0), end: wall(15.5, anchor: t0)))
        let time = try #require(sync.videoTime(at: wall(16, anchor: t0)))
        #expect(abs(time - 16) < 0.01)
    }

    @Test func scriptedViewingMapsPlaybackToVideoTime() throws {
        let script = SyncScript(arguments: ["--start", "20", "--pause", "10:5", "--seek", "30:300"])
        #expect(script.videoTime(at: 4) == 24)
        #expect(script.videoTime(at: 12) == nil) // paused
        #expect(script.videoTime(at: 16) == 31) // resumed where it paused
        #expect(script.videoTime(at: 31) == 301)
        let video = (0..<400).map(Float.init) // one sample per second
        let played = script.samples(from: video, rate: 1)
        #expect(Array(played.prefix(12)) == [20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 0, 0])
        #expect(played[15] == 30 && played[30] == 300)
        // No cue starts in the first two stretches; the first after the seek is due at once.
        #expect(script.firstLines(of: cues).map(\.due) == [30])
    }

    @Test func pauseIsNearSilenceOrAudioThatStops() {
        let events = Recorder<Bool>()
        let detector = PlaybackSilenceDetector(seconds: 0.5, sampleRate: 16_000)
        detector.onChange = { silent, _ in events.append(silent) }
        let t = Date()
        // A fade to −90 dBFS instead of exact zeros still counts.
        detector.append([Float](repeating: 3e-5, count: 9_000), at: t)
        detector.append([Float](repeating: 0.2, count: 1_600), at: t.addingTimeInterval(1))
        // Then nothing arrives at all for a second.
        detector.check(at: t.addingTimeInterval(1.2))
        detector.check(at: t.addingTimeInterval(2))
        detector.append([Float](repeating: 0.2, count: 1_600), at: t.addingTimeInterval(3))
        #expect(events.values == [true, false, true, false])
    }

    @Test func unrelatedSpeechNeverSyncs() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("The quarterly revenue grew by twelve percent", speechEndedAt: t0)
        sync.observe("Please remember to subscribe to the channel", speechEndedAt: t0.addingTimeInterval(5))
        #expect(!sync.isSynced)
    }

    @Test func showsTheFilesLinesOnTheirOwnTime() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours", speechEndedAt: wall(66, anchor: t0))
        // The next line shows at its start — before anyone says it.
        #expect(sync.activeCues(at: wall(67.0, anchor: t0)) == [2])
        #expect(sync.activeCues(at: wall(69.5, anchor: t0)).isEmpty)
        #expect(sync.upcomingCues(at: wall(64, anchor: t0), count: 2) == [1, 2])
    }

    @Test func shortGapsKeepTheLastLineUpSoCaptionsDontBlink() {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours", speechEndedAt: wall(66, anchor: t0))
        #expect(sync.shownCues(at: wall(62.5, anchor: t0)) == [0]) // 1 s before the next line
        #expect(sync.shownCues(at: wall(66.5, anchor: t0)) == [1])
        #expect(sync.shownCues(at: wall(67.5, anchor: t0)) == [2])
        // A long gap follows the last line: it stays a moment, then clears.
        #expect(sync.shownCues(at: wall(69.5, anchor: t0)) == [2])
        #expect(sync.shownCues(at: wall(70.5, anchor: t0)).isEmpty)
    }

    @Test func aSeekMovesTheClockAfterTwoAgreeingLines() throws {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours", speechEndedAt: wall(66, anchor: t0))
        // The viewer skips ahead: now line 4 is heard although the clock says ~70 s.
        let jumped = t0.addingTimeInterval(-230) // new anchor
        sync.observe("Don't worry, my brother will drive us home", speechEndedAt: wall(303, anchor: jumped))
        #expect(abs(try #require(sync.videoTime(at: wall(303, anchor: jumped))) - 303) > 100) // one line isn't enough
        sync.observe("We have to leave before the rain starts", speechEndedAt: wall(306, anchor: jumped))
        #expect(abs(try #require(sync.videoTime(at: wall(306, anchor: jumped))) - 306) < 0.01)
    }

    @Test func pausingFreezesTheClock() throws {
        let sync = SubtitleSync(cues: cues, bias: .zero)
        sync.observe("I was waiting for you at the station for two hours", speechEndedAt: wall(66, anchor: t0))
        sync.pause(at: wall(66.5, anchor: t0))
        #expect(sync.status(at: wall(90, anchor: t0)) == .paused(videoTime: 66.5))
        sync.resume(at: wall(96.5, anchor: t0)) // paused for 30 s
        let time = try #require(sync.videoTime(at: wall(97, anchor: t0)))
        #expect(abs(time - 67) < 0.01)
    }

    @Test func matchesLanguagesWithoutSpaces() {
        let korean = [SubtitleCue(start: 10, end: 12, text: "역에서 두 시간 동안 너를 기다렸어.")]
        let sync = SubtitleSync(cues: korean, bias: .zero)
        sync.observe("역에서 2시간 동안 너를 기다렸어", speechEndedAt: t0) // recognizer wrote the number as a digit
        sync.observe("역에서 두 시간 동안 너를 기다렸어", speechEndedAt: t0)
        #expect(sync.isSynced)
    }

    @Test func diceSimilarity() {
        let a = SubtitleSync.bigrams(SubtitleSync.normalize("Night, night!"))
        #expect(SubtitleSync.dice(a, a) == 1)
        #expect(SubtitleSync.dice(a, SubtitleSync.bigrams("xyz")) == 0)
        #expect(SubtitleSync.normalize("<i>Hello,</i>  World!") == "ihelloiworld" || SubtitleSync.normalize("Hello,  World!") == "helloworld")
    }

    @Test func digitalSilenceMeansPaused() {
        let detector = PlaybackSilenceDetector(seconds: 0.2)
        let changes = Recorder<Bool>()
        detector.onChange = { silent, _ in changes.append(silent) }
        detector.append(Audio.tone(0.5))
        detector.append(Audio.silence(0.3)) // paused
        detector.append(Audio.tone(0.1, amplitude: 0.001)) // quiet scene, not silence
        #expect(changes.values == [true, false])
    }
}

@Suite struct SubtitleSourcesTests {
    @Test func parsesDotEnvFiles() {
        let values = Secrets.parse("""
        # OpenSubtitles
        OPENSUBTITLES_API_KEY=abc123
        export OPENSUBTITLES_USERNAME="isaac"
        OPENSUBTITLES_PASSWORD='p#ss word' # quoted keeps the hash
        EMPTY=
        not a line
        """)
        #expect(values["OPENSUBTITLES_API_KEY"] == "abc123")
        #expect(values["OPENSUBTITLES_USERNAME"] == "isaac")
        #expect(values["OPENSUBTITLES_PASSWORD"] == "p#ss word")
        #expect(values["EMPTY"] == "")
    }

    @Test func signedInAccountStaysInTheKeychain() throws {
        let defaults = UserDefaults(suiteName: "SubtitleSourcesTests.account")!
        defaults.removePersistentDomain(forName: "SubtitleSourcesTests.account")
        let store = MemorySecretStore()
        let (realDefaults, realStore) = (OpenSubtitlesAccount.defaults, OpenSubtitlesAccount.store)
        OpenSubtitlesAccount.defaults = defaults
        OpenSubtitlesAccount.store = store
        defer { OpenSubtitlesAccount.defaults = realDefaults; OpenSubtitlesAccount.store = realStore }

        try OpenSubtitlesAccount.save(username: "friend", password: "secret")
        #expect(Secrets.openSubtitlesLogin?.username == "friend")
        #expect(Secrets.openSubtitlesLogin?.password == "secret")
        #expect(defaults.string(forKey: "openSubtitlesUsername") == "friend")
        #expect(defaults.dictionaryRepresentation().values.contains { $0 as? String == "secret" } == false)

        try OpenSubtitlesAccount.signOut()
        #expect(OpenSubtitlesAccount.username == nil)
        #expect(store.read("password") == nil)

        // The viewer's own API key: Keychain first, trimmed, and wins over any .env value.
        try OpenSubtitlesAccount.saveAPIKey("  my-own-key\n")
        #expect(Secrets.hasOpenSubtitlesAPIKey)
        #expect(Secrets.openSubtitlesAPIKey == "my-own-key")
        #expect(defaults.dictionaryRepresentation().values.contains { $0 as? String == "my-own-key" } == false)
        try OpenSubtitlesAccount.removeAPIKey()
        #expect(!OpenSubtitlesAccount.hasAPIKey)
    }

    @Test func parsesOpenSubtitlesSearchResults() throws {
        let json = """
        {"total_count": 2, "data": [
          {"id": "9001", "type": "subtitle", "attributes": {"language": "en", "download_count": 1234,
            "release": "Parasite.2019.1080p.BluRay",
            "feature_details": {"title": "Parasite", "year": 2019},
            "files": [{"file_id": 42, "file_name": "Parasite.2019.en.srt"}]}},
          {"id": "9002", "type": "subtitle", "attributes": {"language": "ko", "download_count": 7,
            "release": "", "feature_details": {"title": "Episode 5", "parent_title": "Squid Game", "year": 2021,
              "season_number": 1, "episode_number": 5},
            "files": [{"file_id": 43, "file_name": "sg.s01e05.srt"}]}},
          {"id": "bad", "attributes": {"files": []}}
        ]}
        """
        let results = try OpenSubtitlesClient.parseSearch(Data(json.utf8))
        #expect(results.count == 2)
        #expect(results[0] == SubtitleSearchResult(id: "9001", fileID: 42, fileName: "Parasite.2019.en.srt", title: "Parasite",
                                                   year: 2019, language: "en", release: "Parasite.2019.1080p.BluRay",
                                                   downloads: 1234, episode: nil))
        #expect(results[1].title == "Squid Game")
        #expect(results[1].episode == "S01E05")
        #expect(OpenSubtitlesClient.apiLanguage("zh") == "zh-cn")
    }

    @Test func searchParametersAreSortedAndLowercased() async {
        let client = OpenSubtitlesClient(apiKey: "test")
        let url = await client.searchURL("Parasite", languages: ["ko", "en"])
        #expect(url.absoluteString == "https://api.opensubtitles.com/api/v1/subtitles?languages=en,ko&query=parasite")
    }

    // MARK: TV episodes

    @Test func parsesEpisodesTypedIntoTheTitle() {
        #expect(SubtitleQuery.parse("breaking bad s01e01") == SubtitleQuery(title: "breaking bad", season: 1, episode: 1))
        #expect(SubtitleQuery.parse("Breaking Bad S5E14") == SubtitleQuery(title: "Breaking Bad", season: 5, episode: 14))
        #expect(SubtitleQuery.parse("breaking bad 1x01") == SubtitleQuery(title: "breaking bad", season: 1, episode: 1))
        #expect(SubtitleQuery.parse("Breaking Bad season 1 episode 1") == SubtitleQuery(title: "Breaking Bad", season: 1, episode: 1))
        #expect(SubtitleQuery.parse("Parasite") == SubtitleQuery(title: "Parasite", season: nil, episode: nil))
        #expect(!SubtitleQuery.parse("1917").isEpisode) // a film title that is a number
    }

    @Test func episodeFieldsOverrideTheTitle() {
        #expect(SubtitleQuery.parse("breaking bad s01e01", season: "2", episode: "3") == SubtitleQuery(title: "breaking bad", season: 2, episode: 3))
    }

    @Test func episodeSearchURLsUseTheShowAndSortedParameters() async {
        let client = OpenSubtitlesClient(apiKey: "test")
        let query = SubtitleQuery(title: "Breaking Bad", season: 1, episode: 1)
        let byShow = await client.searchURL(query, languages: ["en"], showID: 8882)
        #expect(byShow.absoluteString ==
            "https://api.opensubtitles.com/api/v1/subtitles?episode_number=1&languages=en&parent_feature_id=8882&season_number=1&type=episode")
        let byName = await client.searchURL(query, languages: ["en"], showID: nil)
        #expect(byName.absoluteString ==
            "https://api.opensubtitles.com/api/v1/subtitles?episode_number=1&languages=en&query=breaking+bad&season_number=1&type=episode")
    }

    @Test func parsesShowLookupAndEpisodeResults() throws {
        let features = #"{"data": [{"id": "8882", "type": "tvshow", "attributes": {"title": "breaking bad", "feature_id": "8882"}}]}"#
        #expect(OpenSubtitlesClient.parseShowID(Data(features.utf8)) == 8882)

        let episodes = """
        {"data": [
          {"id": "1", "attributes": {"language": "en", "download_count": 900, "release": "Breaking Bad S01E01 Pilot",
            "feature_details": {"title": "Pilot", "parent_title": "Breaking Bad", "year": 2008, "season_number": 1, "episode_number": 1},
            "files": [{"file_id": 11, "file_name": "a.srt"}]}},
          {"id": "2", "attributes": {"language": "en", "download_count": 500, "release": "Breaking.Bad.S01E01.720p.BluRay",
            "feature_details": {"title": "Pilot", "parent_title": "Breaking Bad", "year": 2008, "season_number": 1, "episode_number": 1},
            "files": [{"file_id": 12, "file_name": "b.srt"}]}},
          {"id": "3", "attributes": {"language": "en", "download_count": 99999, "release": "Breaking.Bad.S02E01.WEB-DL",
            "feature_details": {"title": "Seven Thirty-Seven", "parent_title": "Breaking Bad", "season_number": 2, "episode_number": 1},
            "files": [{"file_id": 13, "file_name": "c.srt"}]}}
        ]}
        """
        let parsed = try OpenSubtitlesClient.parseSearch(Data(episodes.utf8))
        #expect(parsed.map(\.title) == ["Breaking Bad", "Breaking Bad", "Breaking Bad"])
        #expect(parsed[0].episode == "S01E01" && parsed[0].seasonNumber == 1 && parsed[0].episodeNumber == 1)

        let ranked = OpenSubtitlesClient.rank(parsed, for: SubtitleQuery(title: "breaking bad", season: 1, episode: 1))
        // The requested episode first (a BluRay rip before a plain one), however popular others are.
        #expect(ranked.map(\.id) == ["2", "1", "3"])
        #expect(ranked[0].savedFileName == "Breaking Bad S01E01.en.srt")
    }

    @Test func filmSearchesKeepRelevanceBetweenTitles() {
        func result(_ id: String, _ title: String, _ release: String, _ downloads: Int) -> SubtitleSearchResult {
            SubtitleSearchResult(id: id, fileID: 0, fileName: "", title: title, year: nil, language: "en",
                                 release: release, downloads: downloads, episode: nil)
        }
        let ranked = OpenSubtitlesClient.rank([
            result("a", "El Camino", "El.Camino.720p", 10),
            result("b", "Allegiant", "Allegiant.BluRay", 9999),
            result("c", "El Camino", "El.Camino.WEB-DL", 5),
        ], for: SubtitleQuery(title: "breaking bad"))
        #expect(ranked.map(\.id) == ["c", "a", "b"])
        #expect(result("x", "El Camino: A Breaking Bad Movie", "", 0).savedFileName == "El Camino A Breaking Bad Movie.en.srt")
    }

    @Test func filmsAreSavedWithTheirYear() {
        let film = SubtitleSearchResult(id: "x", fileID: 1, fileName: "x.srt", title: "Parasite", year: 2019, language: "ko",
                                        release: "", downloads: 1, episode: nil)
        #expect(film.savedFileName == "Parasite (2019).ko.srt")
    }

    @Test func detectsASubtitleFilesLanguage() {
        let cues = ["밤새 어디 있었어?", "역에서 두 시간 동안 너를 기다렸어.", "걱정 마, 형이 집까지 데려다줄 거야."]
            .enumerated().map { SubtitleCue(start: Double($0.offset), end: Double($0.offset) + 1, text: $0.element) }
        #expect(SubtitleLanguage.detect(cues) == "ko")
    }

    @Test func reusesAnEarlierTranslationOfTheSameFile() throws {
        let folder = try makeTemporaryDirectory()
        let english = folder.appendingPathComponent("Movie.en.srt")
        let cues = [SubtitleCue(start: 1, end: 2, text: "Hi."), SubtitleCue(start: 3, end: 4, text: "Bye.")]
        try SubtitleFile.srt(cues).write(to: english, atomically: true, encoding: .utf8)
        let burmese = [SubtitleCue(start: 1, end: 2, text: "မင်္ဂလာပါ"), SubtitleCue(start: 3, end: 4, text: "တာ့တာ")]
        try SubtitleFile.srt(burmese).write(to: folder.appendingPathComponent("Movie.my.srt"), atomically: true, encoding: .utf8)

        let sentences = SubtitleSentences(cues: cues)
        #expect(SyncTranslations.existingTranslations(for: english, cues: cues, sentences: sentences, target: "my")
                == [0: "မင်္ဂလာပါ", 1: "တာ့တာ"])
        #expect(SyncTranslations.existingTranslations(for: english, cues: cues, sentences: sentences, target: "th").isEmpty)
    }

    @Test func reusesACopyThatJoinedSplitSentences() throws {
        let folder = try makeTemporaryDirectory()
        let english = folder.appendingPathComponent("Movie.en.srt")
        let cues = [SubtitleCue(start: 1, end: 2, text: "I told you"), SubtitleCue(start: 2.1, end: 3, text: "not to go."),
                    SubtitleCue(start: 4, end: 5, text: "Why?")]
        try SubtitleFile.srt(cues).write(to: english, atomically: true, encoding: .utf8)
        let burmese = [SubtitleCue(start: 1, end: 3, text: "မသွားနဲ့လို့ ပြောခဲ့တယ်။"), SubtitleCue(start: 4, end: 5, text: "ဘာလို့လဲ။")]
        let copy = folder.appendingPathComponent("Movie.my.srt")
        try SubtitleFile.srt(burmese).write(to: copy, atomically: true, encoding: .utf8)
        let sentences = SubtitleSentences(cues: cues)
        #expect(sentences.groups == [[0, 1], [2]])
        #expect(SyncTranslations.existingTranslations(for: english, cues: cues, sentences: sentences, target: "my")
                == [0: "မသွားနဲ့လို့ ပြောခဲ့တယ်။", 1: "ဘာလို့လဲ။"])

        // A different file with the same name (other timings) isn't used.
        try SubtitleFile.srt([SubtitleCue(start: 7, end: 8, text: "x")]).write(to: copy, atomically: true, encoding: .utf8)
        #expect(SyncTranslations.existingTranslations(for: english, cues: cues, sentences: sentences, target: "my").isEmpty)
    }
}

@Suite struct AutoPauseTests {
    // Group 0: two cues with a gap (0–2, 3–5). Group 1: one cue (6–8).
    let cues = [SubtitleCue(start: 0, end: 2, text: "Ich"), SubtitleCue(start: 3, end: 5, text: "gehe."),
                SubtitleCue(start: 6, end: 8, text: "Gut.")]
    let groups = [[0, 1], [2]]

    @Test func pausesWhenTheLastCueEnds() {
        #expect(AppState.endedGroup(left: [0], groups: groups, cues: cues, at: 5.05, except: nil) == 0)
    }

    @Test func aGapInsideASentenceIsNotItsEnd() {
        #expect(AppState.endedGroup(left: [0], groups: groups, cues: cues, at: 2.1, except: nil) == nil)
    }

    @Test func aSeekAwayIsNotAnEnd() {
        // Back before the line ended, or far past it.
        #expect(AppState.endedGroup(left: [1], groups: groups, cues: cues, at: 1, except: nil) == nil)
        #expect(AppState.endedGroup(left: [0], groups: groups, cues: cues, at: 60, except: nil) == nil)
    }

    @Test func neverPausesTwiceForOneLine() {
        #expect(AppState.endedGroup(left: [1], groups: groups, cues: cues, at: 8.1, except: 1) == nil)
    }
}
