import Foundation
import Testing
@testable import Subtitler

@Suite struct AudioHistoryTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    /// One second at a time, each second's samples set to its number, at 100 samples/s.
    private func history(seconds: Int, keep: Double = 5) -> AudioHistory {
        let history = AudioHistory(seconds: keep, rate: 100)
        for second in 1...seconds {
            history.append([Float](repeating: Float(second), count: 100), at: start.addingTimeInterval(Double(second)))
        }
        return history
    }

    @Test func clipsTheAudioHeardInASpan() {
        // Second 3's samples arrived by t=3, so they were heard from t=2 to t=3.
        let clip = history(seconds: 4).clip(from: start.addingTimeInterval(2), to: start.addingTimeInterval(3))
        #expect(clip == [Float](repeating: 3, count: 100))
    }

    @Test func forgetsAudioOlderThanItKeeps() {
        let history = history(seconds: 8)
        #expect(history.clip(from: start.addingTimeInterval(1), to: start.addingTimeInterval(2)) == nil)
        #expect(!history.keeps(start.addingTimeInterval(1)))
        #expect(history.keeps(start.addingTimeInterval(4)))
        // Wrapped round the ring: still in order.
        let clip = history.clip(from: start.addingTimeInterval(5.5), to: start.addingTimeInterval(6.5))
        #expect(clip == [Float](repeating: 6, count: 50) + [Float](repeating: 7, count: 50))
    }

    @Test func aGapInDeliveryKeepsEarlierAudioOnTime() {
        let history = AudioHistory(seconds: 10, rate: 100)
        history.append([Float](repeating: 1, count: 100), at: start.addingTimeInterval(1))
        // Nothing arrived for two seconds (a capture path that's quiet while the Mac is).
        history.append([Float](repeating: 4, count: 100), at: start.addingTimeInterval(4))
        #expect(history.clip(from: start, to: start.addingTimeInterval(1)) == [Float](repeating: 1, count: 100))
        #expect(history.clip(from: start.addingTimeInterval(1.5), to: start.addingTimeInterval(2.5))?.allSatisfy { $0 == 0 } == true)
    }

    @Test func whatItSaysItKeepsItCanPlay() {
        let history = history(seconds: 8)
        for tenth in 0...80 {
            let time = start.addingTimeInterval(Double(tenth) / 10)
            if history.keeps(time) { #expect(history.clip(from: time, to: time.addingTimeInterval(0.5)) != nil, "at \(tenth)") }
        }
    }

    @Test func aChunkLongerThanTheBufferKeepsItsEnd() {
        let history = AudioHistory(seconds: 1, rate: 100)
        history.append((0..<300).map(Float.init), at: start.addingTimeInterval(3))
        #expect(history.clip(from: start.addingTimeInterval(2), to: start.addingTimeInterval(3)) == (200..<300).map(Float.init))
    }

    /// Auto-pause only sends the (toggling) play/pause key while something is playing.
    @Test func hearsSoundOnlyWhilePlaying() {
        let history = AudioHistory(seconds: 5, rate: 100)
        let t1 = start.addingTimeInterval(1)
        #expect(!history.hearsSound(at: t1)) // nothing yet
        history.append([Float](repeating: 0.01, count: 100), at: t1) // a quiet scene's room tone
        #expect(history.hearsSound(at: t1.addingTimeInterval(0.1)))
        #expect(!history.hearsSound(at: t1.addingTimeInterval(1))) // audio stopped arriving
        history.append([Float](repeating: 0, count: 100), at: t1.addingTimeInterval(1)) // paused: digital silence
        #expect(!history.hearsSound(at: t1.addingTimeInterval(1.1)))
    }

    @Test func clearForgetsEverything() {
        let history = history(seconds: 2)
        history.clear()
        #expect(history.clip(from: start, to: start.addingTimeInterval(2)) == nil)
        #expect(!history.keeps(start.addingTimeInterval(1.5)))
    }
}

extension AudioHistoryTests {
    /// Why a second pause key must wait: right after the player stops, the sound is still
    /// in the last 0.3 s, so it still counts as playing.
    @Test func stillHearsSoundJustAfterItStops() {
        let history = AudioHistory(seconds: 2, rate: 1000)
        let t = Date()
        history.append([Float](repeating: 0.2, count: 500), at: t)
        history.append([Float](repeating: 0, count: 100), at: t.addingTimeInterval(0.1))
        #expect(history.hearsSound(at: t.addingTimeInterval(0.1)))
    }
}
