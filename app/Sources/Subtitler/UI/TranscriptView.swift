import AppKit
import SwiftUI

/// Every line heard this session, newest at the bottom, for studying: read back what was
/// said, click a word to look it up, copy lines, and hear a line again (or slower) from the last few
/// minutes of audio, whatever player it came from.
struct TranscriptView: View {
    @ObservedObject var state: AppState
    @ObservedObject var player: ClipPlayer
    @ObservedObject var lookup: WordLookup
    /// Scroll to each new line as it arrives. Off lets you read back without being moved.
    @AppStorage("transcriptFollows") private var follows = true

    init(state: AppState) {
        self.state = state
        player = state.clipPlayer
        lookup = state.wordLookup
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            studyControls
            Divider()
            if state.transcript.isEmpty {
                ContentUnavailableView("No lines yet", systemImage: "text.bubble",
                                       description: Text("Lines show up here as they're heard. Start subtitles in the main window."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                lines
            }
            if lookup.entry != nil {
                Divider()
                WordPanel(lookup: lookup, state: state)
            }
        }
        .frame(minWidth: 420, minHeight: 360)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Transcript").font(.title3.weight(.semibold))
                Text("Click a word to look it up. Hear a line again: the last 3 minutes of audio are kept in memory, never saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Follow", isOn: $follows)
                .toggleStyle(.checkbox)
                .help("Scroll to each new line as it's heard.")
            Button("Copy All") { copyAll() }
                .disabled(state.transcript.isEmpty)
            Button("Clear") { state.clearTranscript() }
                .disabled(state.transcript.isEmpty)
        }
        .padding(12)
    }

    private var studyControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Pause the video after each line", isOn: $state.autoPause)
                .help("Like a language-learning player: read and replay each line, then press play to go on. Works with any player.")
            Text("Shortcuts, from any app: ⌃⌥R hear the last line again · ⌃⌥S slower · ⌃⌥K play/pause · ⌃⌥P pause after each line on/off")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = state.notice, notice == AppState.accessNotice {
                NoticeRow(symbol: "exclamationmark.triangle", text: notice, tone: .caution)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var lines: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(state.transcript) { entry in
                        TranscriptRow(entry: entry, state: state, isPlaying: player.playing == entry.id)
                            .id(entry.id)
                        Divider()
                    }
                }
                .padding(.horizontal, 12)
            }
            .onChange(of: state.transcript.last?.id) { _, last in
                guard follows, let last else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onAppear { if let last = state.transcript.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
    }

    private func copyAll() {
        let text = state.transcript.map { entry in
            entry.original == entry.translation ? entry.original : "\(entry.original)\n\(entry.translation)"
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct TranscriptRow: View {
    let entry: TranscriptEntry
    let state: AppState
    let isPlaying: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                // Words are links to look up; the translation stays selectable for copying.
                WordLinks(text: entry.original, language: entry.language) { range in
                    state.wordLookup.show(range, in: entry.original, language: entry.language)
                }
                .font(.title3)
                Group {
                    if entry.translation != entry.original {
                        Text(entry.translation)
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.start, format: .dateTime.hour().minute().second())
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            replayButtons
        }
        .padding(.vertical, 8)
        .contextMenu {
            Button("Copy Line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.original, forType: .string)
            }
        }
    }

    @ViewBuilder
    private var replayButtons: some View {
        let available = state.canReplay(entry)
        HStack(spacing: 4) {
            Button {
                isPlaying ? state.clipPlayer.stop() : state.replay(entry)
            } label: {
                Image(systemName: isPlaying ? "stop.fill" : "play.fill")
            }
            .help(available ? "Hear this line again" : "Its audio is older than 3 minutes")
            .accessibilityLabel(isPlaying ? "Stop" : "Hear this line again")
            Button {
                state.replay(entry, slow: true)
            } label: {
                Image(systemName: "tortoise.fill")
            }
            .help("Hear it slower")
            .accessibilityLabel("Hear this line slower")
        }
        .buttonStyle(.borderless)
        .disabled(!available && !isPlaying)
    }
}

/// A line whose every word can be clicked.
private struct WordLinks: View {
    let text: String
    let language: String
    let onWord: (Range<String.Index>) -> Void
    private static let scheme = "subtitler-word"

    var body: some View {
        let words = WordDictionary.words(in: text, language: language)
        var attributed = AttributedString(text)
        for (index, word) in words.enumerated() {
            if let range = Range(word, in: attributed) { attributed[range].link = URL(string: "\(Self.scheme):\(index)") }
        }
        return Text(attributed)
            .tint(.primary)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.scheme, let index = Int(url.absoluteString.dropFirst(Self.scheme.count + 1)),
                      words.indices.contains(index) else { return .discarded }
                onWord(words[index])
                return .handled
            })
    }
}

/// The picked word: its dictionary form and entry (offline, from the Dictionary app's
/// dictionaries), and on request what it means in its sentence.
private struct WordPanel: View {
    @ObservedObject var lookup: WordLookup
    @ObservedObject var state: AppState

    var body: some View {
        if let entry = lookup.entry {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.word).font(.title2.weight(.semibold))
                    if let lemma = entry.lemma {
                        Text("→ \(lemma)").font(.title3).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Dictionary") { WordDictionary.openInDictionary(entry.lemma ?? entry.word) }
                        .help("Open it in the Dictionary app")
                    Button {
                        lookup.close()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close")
                }
                if let definition = entry.definition {
                    ScrollView {
                        Text(definition)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                    // macOS gives the first dictionary that has the word, whatever its language.
                    Text("From the Dictionary app's first dictionary with this word — check it's the right language.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text("No dictionary entry. Turn on a \(Languages.name(entry.language)) dictionary in the Dictionary app's Settings (free, works offline).")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Dictionary") { WordDictionary.openDictionaryApp() }
                    }
                }
                explanation(for: entry)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func explanation(for entry: WordLookup.Entry) -> some View {
        switch lookup.explanation {
        case .none:
            if let explainer = state.wordExplainer {
                Button("Explain in this sentence") { lookup.explain(with: explainer, to: state.explanationLanguage) }
                    .help("Ask the translation model what the word means here")
            } else {
                Text("While subtitles translate with Gemma or a cloud model, it can explain the word in its sentence.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Explaining…").foregroundStyle(.secondary)
            }
        case .done(let text):
            Text(text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            NoticeRow(symbol: "exclamationmark.triangle", text: message, tone: .caution)
        }
    }
}
