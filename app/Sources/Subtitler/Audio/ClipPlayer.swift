import AVFoundation

/// Plays a line's audio again, at normal speed or slower (same pitch). The capture leaves
/// out the app's own sound, so a replay is never heard and transcribed as a new line.
@MainActor
final class ClipPlayer: ObservableObject {
    /// The line being played, for the Transcript window.
    @Published private(set) var playing: UUID?
    static let slowRate: Float = 0.7

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let speed = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: SystemAudioCapture.sampleRate, channels: 1)!
    /// Bumped per replay: a stopped replay's late "finished" must not end the next one,
    /// even of the same line.
    private var replay = 0
    private var configObserver: NSObjectProtocol?

    init() {
        engine.attach(player)
        engine.attach(speed)
        engine.connect(player, to: speed, format: format)
        engine.connect(speed, to: engine.mainMixerNode, format: format)
        // Switching output (headphones, AirPods) stops the engine without finishing the clip.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func play(_ samples: [Float], slow: Bool, id: UUID) {
        stop()
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        speed.rate = slow ? Self.slowRate : 1
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return
        }
        playing = id
        replay += 1
        let token = replay
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.replay == token else { return }
                self.playing = nil
                self.engine.pause() // idle until the next replay
            }
        }
        player.play()
    }

    func stop() {
        replay += 1
        player.stop()
        if engine.isRunning { engine.pause() }
        playing = nil
    }
}
