#if canImport(KSPlayer)
import AngelLiveCore
import AVFoundation
import AVKit
import Foundation
import KSPlayer
import Testing
@testable import AngelLiveDependencies

extension DualStreamPlayerTests {
    func setup() -> (DualStreamPlayer, FakePlayer, FakePlayer, Probe) {
        let video = FakePlayer()
        let audio = FakePlayer()
        let options = PlayerOptions()
        options.dualStreamAudio = DualStreamAudioConfiguration(
            url: URL(string: "https://media.example.invalid/audio")!, userAgent: "audio-agent", headers: [:], decryption: nil
        )
        let player = DualStreamPlayer(url: URL(string: "https://media.example.invalid/video")!, options: options,
                                      primaryFactory: { _, _ in video }, audioFactory: { _, _ in audio })
        let probe = Probe()
        player.delegate = probe
        return (player, video, audio, probe)
    }

    func combinedOptions(decryption: LivePlaybackDecryption? = nil) -> PlayerOptions {
        let options = PlayerOptions()
        options.formatContextOptions["decryption_key"] = decryption?.key
        options.dualStreamAudio = DualStreamAudioConfiguration(
            url: URL(string: "https://media.example.invalid/audio?sig=a&b=1")!, userAgent: "agent", headers: [:],
            decryption: decryption, sharesVideoRequest: true
        )
        return options
    }

    func combinedSetup(decryption: LivePlaybackDecryption? = nil,
                               writer: @escaping DualStreamPlayer.ManifestWriter = { try await $0.write() })
        -> (DualStreamPlayer, [(URL, KSOptions)], () -> [FakePlayer], FakePlayer, Probe) {
        var created: [FakePlayer] = []
        var requests: [(URL, KSOptions)] = []
        let audio = FakePlayer()
        let player = DualStreamPlayer(
            url: URL(string: "https://media.example.invalid/video")!, options: combinedOptions(decryption: decryption),
            primaryFactory: { url, options in
                requests.append((url, options))
                let fake = FakePlayer()
                created.append(fake)
                return fake
            },
            audioFactory: { _, _ in audio },
            writeManifest: writer
        )
        let probe = Probe()
        player.delegate = probe
        return (player, requests, { created }, audio, probe)
    }

    /// Hold completion after a real atomic write. A cancelled write can still return
    /// a file, and two requests can finish in either order without any timed sleeps.
    struct ManifestGate: Sendable {
        struct Write: Sendable {
            let url: URL
            let completion: CheckedContinuation<Void, Error>
        }
        private let writes = AsyncStream<Write>.makeStream()

        func write(_ manifest: SeparateAudioManifest) async throws {
            do { try await manifest.write() }
            catch { writes.continuation.finish(); throw error }
            try await withCheckedThrowingContinuation { continuation in
                writes.continuation.yield(Write(url: manifest.fileURL, completion: continuation))
            }
        }

        func next() async throws -> Write {
            var iterator = writes.stream.makeAsyncIterator()
            return try #require(await iterator.next())
        }
    }

    enum FixtureError: Error { case failed }

    @MainActor final class Probe: MediaPlayerDelegate {
        var finishCount = 0
        var endCount = 0
        var loadCount = 0
        func readyToPlay(player: some MediaPlayerProtocol) {}
        func changeLoadState(player: some MediaPlayerProtocol) { loadCount += 1 }
        func changeBuffering(player: some MediaPlayerProtocol, progress: UInt8) {}
        func changePlaybackTime(player: some MediaPlayerProtocol, time: TimeInterval) {}
        func playBack(player: some MediaPlayerProtocol, loopCount: Int) {}
        func reachEndOfStream(player: some MediaPlayerProtocol) { endCount += 1 }
        func finish(player: some MediaPlayerProtocol, error: Error?) { finishCount += 1 }
        func playerDidClear(player: some MediaPlayerProtocol) {}
    }

    @MainActor final class FakePlayer: NSObject, @preconcurrency MediaPlayerProtocol {
        weak var delegate: MediaPlayerDelegate?
        let view = UIView()
        var duration: TimeInterval = 45
        var fileSize: Int64 = 0
        var naturalSize: CGSize = .zero
        var chapters: [Chapter] = []
        var currentPlaybackTime: TimeInterval = 0
        var playbackRate: Float = 1
        let dynamicInfo = DynamicInfo(metadata: { [:] }, bytesRead: { 0 }, audioBitrate: { 0 }, videoBitrate: { 0 })
        var ioContext: AbstractAVIOContext? { nil }
        var playableTime: TimeInterval = 45
        var isReadyToPlay = true
        var playbackState: MediaPlaybackState = .idle
        var loadState: MediaLoadState = .playable
        var seekable = true
        var isMuted = false
        var allowsExternalPlayback = false
        var usesExternalPlaybackWhileExternalScreenIsActive = false
        var playbackVolume: Float = 1
        var subtitleDataSource: (any ConstantSubtitleDataSource)? { nil }
        private let coordinatorPlayer = AVPlayer()
        var playbackCoordinator: AVPlaybackCoordinator { coordinatorPlayer.playbackCoordinator }
        var pipController: KSPictureInPictureProtocol?
        var seeks: [TimeInterval] = []
        var pendingSeeks: [@MainActor @Sendable (Bool) -> Void] = []
        override init() { super.init() }
        required init(url: URL, options: KSOptions, formatContext: FormatContext?) { super.init() }
        var prepareCount = 0
        func prepareToPlay() { prepareCount += 1 }
        func seek(time: TimeInterval, completion: @MainActor @escaping @Sendable (Bool) -> Void) { seeks.append(time); pendingSeeks.append(completion) }
        func completeSeek(_ result: Bool) { guard !pendingSeeks.isEmpty else { return }; pendingSeeks.removeFirst()(result) }
        func play() { playbackState = .playing }
        func pause() { playbackState = .paused }
        func stop() { playbackState = .stopped }
        func reset() { playbackState = .idle }
        func replace(playerItem _: PlayerItem, options _: KSOptions) {}
        func replace(io: Either<URL, AbstractAVIOContext>, options: KSOptions) {}
        func startRecord(url: URL) {}
        func stopRecord() {}
        func enterBackground() {}
        func enterForeground() {}
        func thumbnailImageAtCurrentTime() async -> CGImage? { nil }
        func tracks(mediaType: AVMediaType) -> [MediaPlayerTrack] { [] }
        func select(track: some MediaPlayerTrack) {}
        func configPIP() {}
    }
}
#endif
