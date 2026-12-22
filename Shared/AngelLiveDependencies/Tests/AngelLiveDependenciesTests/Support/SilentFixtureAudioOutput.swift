#if canImport(KSPlayer)
import AVFoundation
import KSPlayer

/// Video-only fixtures keep KSMEPlayer's required audio sink inert.
final class SilentFixtureAudioOutput: AudioOutput {
    weak var renderSource: AudioOutputRenderSourceDelegate?
    var playbackRate: Float = 1
    var volume: Float = 1
    var outputLatency: TimeInterval = 0
    var isMuted = true
    @MainActor init() {}
    @MainActor func prepare(audioFormat: AVAudioFormat) {}
    @MainActor func play() {}
    @MainActor func pause() {}
    func flush() {}
    func stop() {}
}
#endif
