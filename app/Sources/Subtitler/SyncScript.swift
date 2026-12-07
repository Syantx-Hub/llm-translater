import Foundation

/// What a viewer does to the video during a `--file --sync` run, so following them can be
/// measured: start part-way in (`--start S`), skip (`--seek AT:TO`) and pause
/// (`--pause AT:SECONDS`). Times: `AT` is seconds of playback since the run started; `S`
/// and `TO` are positions in the video.
struct SyncScript {
    struct Piece {
        /// When the piece starts, in seconds of playback.
        let at: Double
        /// The video position it plays from; nil while paused (digital silence).
        let video: Double?
        var length: Double
    }

    private(set) var pieces: [Piece]

    init(arguments: [String]) {
        func values(_ name: String) -> [String] {
            arguments.indices.filter { arguments[$0] == name && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
        }
        pieces = [Piece(at: 0, video: values("--start").first.flatMap(Double.init) ?? 0, length: .infinity)]
        var events: [(at: Double, apply: (inout SyncScript) -> Void)] = []
        for value in values("--seek") {
            let parts = value.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2 else { continue }
            events.append((parts[0], { $0.cut(at: parts[0], then: [Piece(at: parts[0], video: parts[1], length: .infinity)]) }))
        }
        for value in values("--pause") {
            let parts = value.split(separator: ":").compactMap { Double($0) }
            guard parts.count == 2 else { continue }
            events.append((parts[0], { script in
                let resume = script.videoTime(at: parts[0]) ?? 0
                script.cut(at: parts[0], then: [Piece(at: parts[0], video: nil, length: parts[1]),
                                                Piece(at: parts[0] + parts[1], video: resume, length: .infinity)])
            }))
        }
        for event in events.sorted(by: { $0.at < $1.at }) { event.apply(&self) }
    }

    var isPlain: Bool { pieces.count == 1 && pieces[0].video == 0 }

    private mutating func cut(at time: Double, then next: [Piece]) {
        guard let index = pieces.lastIndex(where: { $0.at <= time }) else { return }
        pieces[index].length = time - pieces[index].at
        pieces = Array(pieces[...index]) + next
    }

    /// The video position at a moment of playback; nil while paused.
    func videoTime(at time: Double) -> Double? {
        guard let piece = pieces.last(where: { $0.at <= time }), let video = piece.video else { return nil }
        return video + (time - piece.at)
    }

    /// The audio to play: the video's samples, cut and paused as scripted.
    func samples(from video: [Float], rate: Double) -> [Float] {
        var out: [Float] = []
        for piece in pieces {
            let count = piece.length.isFinite ? Int(piece.length * rate) : nil
            guard let position = piece.video else {
                out += [Float](repeating: 0, count: count ?? 0)
                continue
            }
            let from = min(video.count, Int(position * rate))
            let to = count.map { min(video.count, from + $0) } ?? video.count
            out += video[from..<to]
        }
        return out
    }

    /// For each piece that plays, when (in playback seconds) its first subtitle is due.
    func firstLines(of cues: [SubtitleCue]) -> [(piece: Int, due: Double)] {
        pieces.indices.compactMap { index in
            let piece = pieces[index]
            guard let video = piece.video,
                  let cue = cues.first(where: { $0.start >= video && $0.start < video + piece.length }) else { return nil }
            return (index, piece.at + cue.start - video)
        }
    }
}

/// `SubtitleSync` shared by the pipeline's callback and the pause detector in a run.
final class LockedSync: @unchecked Sendable {
    let sync: SubtitleSync
    private let lock = NSLock()
    init(_ sync: SubtitleSync) { self.sync = sync }
    func with<T>(_ body: (SubtitleSync) -> T) -> T { lock.withLock { body(sync) } }
}
