#if canImport(KSPlayer)
import AVFoundation
import AVKit
import Foundation
import KSPlayer

extension DualStreamPlayer {
    public var duration: TimeInterval { primary.duration }
    public var fileSize: Int64 { primary.fileSize }
    public var naturalSize: CGSize { primary.naturalSize }
    public var chapters: [Chapter] { primary.chapters }
    public var currentPlaybackTime: TimeInterval { primary.currentPlaybackTime }
    public var dynamicInfo: DynamicInfo { primary.dynamicInfo }
    public var ioContext: AbstractAVIOContext? { primary.ioContext }
    public var playableTime: TimeInterval { primary.playableTime }
    public var isReadyToPlay: Bool { !awaitingManifest && primary.isReadyToPlay }
    public var playbackState: MediaPlaybackState { awaitingManifest ? requestedState : primary.playbackState }
    public var loadState: MediaLoadState { manifestTask != nil ? .loading : primary.loadState }
    public var isPlaying: Bool { !awaitingManifest && primary.isPlaying }
    public var seekable: Bool { !awaitingManifest && primary.seekable }
    public var subtitleDataSource: (any ConstantSubtitleDataSource)? { primary.subtitleDataSource }
    public var playbackCoordinator: AVPlaybackCoordinator { coordinator }

    // A video-only route/PiP would bypass the logical command owner. These optional
    // presentations remain unavailable for separate audio until both streams can move.
    public var allowsExternalPlayback: Bool { get { false } set {} }
    public var usesExternalPlaybackWhileExternalScreenIsActive: Bool { get { false } set {} }
    public var isExternalPlaybackActive: Bool { false }
    public var pipController: KSPictureInPictureProtocol? { get { nil } set {} }
    public func configPIP() {}

    public func startRecord(url: URL) { primary.startRecord(url: url) }
    public func stopRecord() { primary.stopRecord() }
    public func tracks(mediaType: AVMediaType) -> [MediaPlayerTrack] {
        guard !usesCombinedInput else { return primary.tracks(mediaType: mediaType) }
        return mediaType == .audio ? (audio?.tracks(mediaType: mediaType) ?? []) : primary.tracks(mediaType: mediaType)
    }
    public func thumbnailImageAtCurrentTime() async -> CGImage? { await primary.thumbnailImageAtCurrentTime() }

    var audioCurrentPlaybackTime: TimeInterval? { audio?.currentPlaybackTime }
    var audioPlaybackState: MediaPlaybackState? { audio?.playbackState }
    var audioLoadState: MediaLoadState? { audio?.loadState }
    var audioDrift: TimeInterval? {
        guard let audio else { return nil }
        let drift = audio.currentPlaybackTime - primary.currentPlaybackTime
        return drift.isFinite ? drift : nil
    }
}

extension DualStreamPlayer: AVPlaybackCoordinatorPlaybackControlDelegate {
    public func playbackCoordinator(_: AVDelegatingPlaybackCoordinator, didIssue command: AVDelegatingPlaybackCoordinatorPlayCommand) async {
        guard command.expectedCurrentItemIdentifier == coordinator.currentItemIdentifier else { return }
        play()
    }
    public func playbackCoordinator(_: AVDelegatingPlaybackCoordinator, didIssue command: AVDelegatingPlaybackCoordinatorPauseCommand) async {
        guard command.expectedCurrentItemIdentifier == coordinator.currentItemIdentifier else { return }
        pause()
    }
    public func playbackCoordinator(_: AVDelegatingPlaybackCoordinator, didIssue command: AVDelegatingPlaybackCoordinatorSeekCommand) async {
        guard command.expectedCurrentItemIdentifier == coordinator.currentItemIdentifier else { return }
        // AVFoundation requires a coordinated seek to stay paused until a new PlayCommand.
        pause()
        _ = await seek(time: command.itemTime.seconds)
    }
    public func playbackCoordinator(_: AVDelegatingPlaybackCoordinator, didIssue _: AVDelegatingPlaybackCoordinatorBufferingCommand) async {}
}
#endif
