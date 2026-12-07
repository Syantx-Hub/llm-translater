import Foundation

/// The last few minutes of what the Mac played, in memory only and never written to disk,
/// so a line can be heard again. Samples are timed by when they arrive, like the rest of
/// the pipeline (`SpokenSpan`), so a line's span picks out its audio.
final class AudioHistory: @unchecked Sendable {
    let rate: Double
    private let capacity: Int
    private let lock = NSLock()
    /// A ring: `write` is where the next sample goes, `filled` how many are valid.
    private var ring: [Float] = []
    private var write = 0
    private var filled = 0
    /// When the newest sample was heard.
    private var newest: Date?

    init(seconds: Double = 180, rate: Double = SystemAudioCapture.sampleRate) {
        self.rate = rate
        capacity = max(1, Int(seconds * rate))
    }

    func append(_ chunk: [Float], at now: Date = Date()) {
        lock.withLock {
            if ring.isEmpty { ring = [Float](repeating: 0, count: capacity) }
            // Capture paths that deliver nothing while the Mac is silent leave a gap; fill it
            // with silence so earlier audio keeps its time.
            if let newest {
                let gap = Int((now.timeIntervalSince(newest) - Double(chunk.count) / rate) * rate)
                if gap > Int(rate / 4) { put([Float](repeating: 0, count: min(gap, capacity))) }
            }
            put(chunk.count > capacity ? Array(chunk.suffix(capacity)) : chunk)
            newest = now
        }
    }

    /// The audio heard between `start` and `end`, or nil if it's no longer (or not yet) kept.
    func clip(from start: Date, to end: Date) -> [Float]? {
        lock.withLock {
            guard let newest, end > start else { return nil }
            let back = { (time: Date) in Int((newest.timeIntervalSince(time) * self.rate).rounded()) }
            let from = back(start), to = max(0, back(end))
            guard from <= filled, from > to else { return nil }
            return (0..<(from - to)).map { ring[(write - from + $0 + capacity) % capacity] }
        }
    }

    /// Whether audio from `time` on is kept: it's no older than the buffer, and already heard.
    func keeps(_ time: Date) -> Bool {
        lock.withLock {
            guard let newest else { return false }
            let back = Int((newest.timeIntervalSince(time) * rate).rounded())
            return back > 0 && back <= filled
        }
    }

    /// Whether something is playing: audio arrived in the last half second and its last
    /// `seconds` aren't digital silence. A paused player sends silence (or nothing), while
    /// even a quiet scene has room tone above `PlaybackSilenceDetector.silenceLevel`.
    func hearsSound(over seconds: Double = 0.3, at now: Date = Date()) -> Bool {
        lock.withLock {
            guard let newest, now.timeIntervalSince(newest) < 0.5, filled > 0 else { return false }
            let count = max(1, min(filled, Int(seconds * rate)))
            return (1...count).contains { abs(ring[(write - $0 + capacity) % capacity]) >= PlaybackSilenceDetector.silenceLevel }
        }
    }

    /// Forgets everything and frees the memory.
    func clear() {
        lock.withLock {
            ring = []
            write = 0
            filled = 0
            newest = nil
        }
    }

    private func put(_ samples: [Float]) {
        for sample in samples {
            ring[write] = sample
            write = (write + 1) % capacity
        }
        filled = min(capacity, filled + samples.count)
    }
}
