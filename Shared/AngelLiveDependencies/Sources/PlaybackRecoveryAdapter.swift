//
//  PlaybackRecoveryAdapter.swift
//  AngelLiveDependencies
//
//  把 AngelLiveCore 的纯算法协调器(PlaybackRecoveryCoordinator)接到 KSPlayer 上的「胶水层」。
//
//  分层背景:
//  - AngelLiveCore 的 PlaybackRecoveryCoordinator 是纯状态机,故意不依赖 KSPlayer,可单测、三端共享。
//  - 但「从 KSPlayerLayer 读采样」「KSPlayerState → 抽象状态」「把 VM 动作包成 RecoveryActions」这层
//    与内核绑定,进不了 Core。本文件就是这层,放在三端都 import 的 AngelLiveDependencies 里,
//    于是三端 VM 不再各写一份,只需 conform 一个协议 + 传一份平台 config。
//
import Foundation
import AngelLiveCore

#if canImport(KSPlayer)
import KSPlayer

/// KSPlayerLayer drops the media sender when it forwards state, time and finish to its coordinator.
/// Check the sender here, before an engine retired by replacement or fallback can mutate the layer.
@MainActor
public final class LiveKSPlayerCallbacks: MediaPlayerDelegate {
    private weak var layer: KSPlayerLayer?
    public var onPlaybackTime: ((KSPlayerLayer, TimeInterval, TimeInterval) -> Void)?
    public weak var diagnostics: PlaybackDiagnosticsSession?
    private var startPositionSeek: (id: UUID, player: ObjectIdentifier, url: URL)?

    public init() {}

    public func bind(to layer: KSPlayerLayer) {
        if self.layer !== layer {
            unbind()
            self.layer = layer
        }
        if layer.player.delegate !== self {
            layer.player.delegate = self
        }
    }

    public func unbind() {
        if let layer, layer.player.delegate === self {
            layer.player.delegate = layer
        }
        startPositionSeek = nil
        layer = nil
    }

    public func isBound(to layer: KSPlayerLayer) -> Bool {
        self.layer === layer && layer.player.delegate === self
    }

    /// A queued KS media callback supplies its player, but not its originating item.
    /// Reopen with a distinct sender while retaining the mounted layer and its coordinator.
    public func reopen(_ layer: KSPlayerLayer, url: URL, options: KSOptions) {
        (layer.options as? PlayerOptions)?.subtitleSession?.invalidatePlayback()
        bind(to: layer)
        startPositionSeek = nil
        let previous = layer.player
        let preferredType = options.playerTypes.first ?? KSAVPlayer.self
        let sameType = type(of: previous) == preferredType
        if sameType, !options.isAutoPlay {
            // This sets the layer's internal autoplay flag without playing or preparing the old media.
            layer.set(url: url, options: options)
        }
        if layer.isPictureInPictureActive || previous.isExternalPlaybackActive {
            // An active system presentation owns this media instance. Keep its controller attached.
            if !sameType, !options.isAutoPlay { layer.pause() }
            previous.replace(url: url, options: options)
            if let complexLayer = layer as? KSComplexPlayerLayer {
                previous.pipController?.setValue(complexLayer, forKey: "delegate")
            }
            layer.prepareToPlay()
            if options.isAutoPlay { layer.play() }
            return
        }

        let contentMode = previous.contentMode
        let subtitleMode = layer.subtitleView.contentMode
        let muted = previous.isMuted
        let allowsExternal = previous.allowsExternalPlayback
        let usesExternalScreen = previous.usesExternalPlaybackWhileExternalScreenIsActive
        layer.subtitleView.removeFromSuperview()
        if sameType {
            // For the same URL and type, set(url:) alone replays the old sender.
            // The layer's player setter transfers volume/rate and replaces its mounted view.
            let next = preferredType.init(url: url, options: options)
            next.isMuted = muted
            layer.player = next
        }
        layer.set(url: url, options: options)
        bind(to: layer)
        layer.player.contentMode = contentMode
        layer.subtitleView.contentMode = subtitleMode
        layer.player.isMuted = muted
        layer.player.allowsExternalPlayback = allowsExternal
        layer.player.usesExternalPlaybackWhileExternalScreenIsActive = usesExternalScreen
        if !options.isAutoPlay { layer.prepareToPlay() }
    }

    private func currentLayer(for sender: some MediaPlayerProtocol) -> KSPlayerLayer? {
        guard let layer, layer.player === sender, sender.delegate === self else { return nil }
        return layer
    }

    public func seekToStartPosition(_ time: TimeInterval, on layer: KSPlayerLayer) {
        (layer.options as? PlayerOptions)?.subtitleSession?.invalidatePlayback()
        let id = UUID()
        startPositionSeek = (id, ObjectIdentifier(layer.player), layer.url)
        diagnostics?.resetPlaybackClockBaseline()
        // readyToPlay may call play() while this async seek is still in flight.
        layer.seek(time: time, autoPlay: true) { [weak self] _ in
            guard let self, self.startPositionSeek?.id == id else { return }
            self.startPositionSeek = nil
        }
    }

    fileprivate func isSeekingStartPosition(on layer: KSPlayerLayer) -> Bool {
        guard let startPositionSeek else { return false }
        return startPositionSeek.player == ObjectIdentifier(layer.player) && startPositionSeek.url == layer.url
    }

    public func readyToPlay(player: some MediaPlayerProtocol) {
        guard let layer = currentLayer(for: player) else { return }
        // The layer snapshots subtitleInfos into audioRecognizes immediately
        // before starting playback. Never mutate its array on a running player.
        if #available(iOS 26, macOS 26, tvOS 26, *), player is KSMEPlayer {
            layer.subtitleModel.addSubtitle(info: SubtitleMEReceiver())
        }
        layer.readyToPlay(player: player)
    }

    public func changeLoadState(player: some MediaPlayerProtocol) {
        guard let layer = currentLayer(for: player) else { return }
        // KSPlayerLayer itself skips this transition; a quick seek may produce no intermediate tick.
        if player.playbackState == .seeking {
            (layer.options as? PlayerOptions)?.subtitleSession?.invalidatePlayback()
            diagnostics?.resetPlaybackClockBaseline()
        }
        layer.changeLoadState(player: player)
    }

    public func changeBuffering(player: some MediaPlayerProtocol, progress: UInt8) {
        currentLayer(for: player)?.changeBuffering(player: player, progress: progress)
    }

    public func changePlaybackTime(player: some MediaPlayerProtocol, time: TimeInterval) {
        guard let layer = currentLayer(for: player) else { return }
        layer.changePlaybackTime(player: player, time: time)
        if currentLayer(for: player) === layer {
            onPlaybackTime?(layer, time, player.duration)
        }
    }

    public func playBack(player: some MediaPlayerProtocol, loopCount: Int) {
        currentLayer(for: player)?.playBack(player: player, loopCount: loopCount)
    }

    public func reachEndOfStream(player: some MediaPlayerProtocol) {
        currentLayer(for: player)?.reachEndOfStream(player: player)
    }

    public func finish(player: some MediaPlayerProtocol, error: Error?) {
        guard let layer = currentLayer(for: player) else { return }
        (layer.options as? PlayerOptions)?.subtitleSession?.stop()
        layer.finish(player: player, error: error)
        // KSComplexPlayerLayer can synchronously switch to its next engine on failure.
        if self.layer === layer, layer.player !== player {
            bind(to: layer)
        }
    }

    public func playerDidClear(player: some MediaPlayerProtocol) {
        currentLayer(for: player)?.playerDidClear(player: player)
    }
}

public extension PlaybackDiagnosticsSession {
    func observeMediaState(_ state: KSPlayerState, on layer: KSPlayerLayer) {
        guard canObserveMediaClock(on: layer) else { return }
        switch state {
        case .readyToPlay:
            recordReadyPlayhead(layer.player.currentPlaybackTime)
        case .bufferFinished:
            observeMediaTime(layer.player.currentPlaybackTime, on: layer)
        default:
            break
        }
    }

    func observeMediaTime(_ time: TimeInterval, on layer: KSPlayerLayer) {
        guard canObserveMediaClock(on: layer) else { return }
        observeRealtimePlayhead(time, isPlaying: startupClockIsPlaying(layer.player))
    }

    fileprivate func canObserveMediaClock(on layer: KSPlayerLayer) -> Bool {
        let player = layer.player
        if player.playbackState == .seeking ||
            (player.delegate as? LiveKSPlayerCallbacks)?.isSeekingStartPosition(on: layer) == true {
            resetPlaybackClockBaseline()
            return false
        }
        return player.isReadyToPlay
    }
}

@MainActor
private func startupClockIsPlaying(_ player: any MediaPlayerProtocol) -> Bool {
    // KSME can deliver advancing media time while its buffering policy still reports loading.
    // KSAV's isPlaying reads AVPlayer.timeControlStatus, including its actual waits and pauses.
    player.isPlaying || (player is KSMEPlayer && player.playbackState == .playing)
}
#endif

// MARK: - Host 协议

/// 播放恢复协调器对宿主 VM 的要求。三端 VM 已有这些成员(签名一致),conform 即可,无需新增适配代码。
///
/// 标 `@MainActor`:协调器的恢复动作都在主线程触发,这里统一隔离,免去各调用点的 hop。
@MainActor
public protocol PlaybackRecoveryHost: AnyObject {
    /// 当前监视的播放层,供 1Hz 采样读取 dynamicInfo / playhead。
    var watchedPlayerLayer: KSPlayerLayer? { get }
    /// 当前线路索引。
    var currentCdnIndex: Int { get }
    /// 当前清晰度索引。
    var currentQualityIndex: Int { get }
    /// 切到指定线路/清晰度(= switchCDN / refreshSameURL 的落地动作)。
    func changePlayUrl(cdnIndex: Int, urlIndex: Int)
    /// 重新拉取播放参数(= reloadPlayArgs)。
    func refreshPlayback()
    /// 下一条可用线路;仅 1 条时返回 nil(由协调器回退 refresh)。
    func nextCdnIndex() -> Int?
    /// 恢复预算用尽:检查直播状态并落地错误页/下播判定。
    func checkLiveStatusOnError(error: Error)
}

// MARK: - 工厂

public enum PlaybackRecoveryFactory {

    /// 用宿主 VM + 平台 config 组装协调器。三端共用此工厂,平台差异只在传入的 config。
    ///
    /// - Parameters:
    ///   - host: 宿主 VM(弱引用捕获,不形成环)。
    ///   - config: 平台调参,iOS 传 `.phone(...)`、macOS/tvOS 传 `.desktopTV(...)`。
    @MainActor
    public static func make(
        host: PlaybackRecoveryHost,
        config: RecoveryConfig,
        diagnostics: PlaybackDiagnosticsSession? = nil,
        observesMediaCallbacks: Bool = false
    ) -> PlaybackRecoveryCoordinator {
        let actions = RecoveryActions(
            refreshSameURL: { [weak host] in
                guard let host else { return }
                host.changePlayUrl(cdnIndex: host.currentCdnIndex, urlIndex: host.currentQualityIndex)
            },
            switchCDN: { [weak host] in
                guard let host else { return }
                if let next = host.nextCdnIndex() {
                    host.changePlayUrl(cdnIndex: next, urlIndex: 0)
                } else {
                    host.refreshPlayback()   // 单 CDN 无可切,回退同源刷新
                }
            },
            reloadPlayArgs: { [weak host] in
                host?.refreshPlayback()
            },
            reportFailed: { [weak host] reason in
                guard let host else { return }
                let error = NSError(
                    domain: "AngelLive.Player.Recovery",
                    code: -1001,
                    userInfo: [NSLocalizedDescriptionKey: reason]
                )
                host.checkLiveStatusOnError(error: error)
            }
        )
        let observeSample: @MainActor (PlaybackSample) -> Void = { [weak host, weak diagnostics] sample in
            #if canImport(KSPlayer)
            if observesMediaCallbacks {
                guard let diagnostics, let layer = host?.watchedPlayerLayer else { return }
                let diagnosticSample = PlaybackSample(bytesRead: sample.bytesRead, playhead: sample.playhead,
                                                      buffered: sample.buffered, isPlaying: startupClockIsPlaying(layer.player))
                diagnostics.observeSample(diagnosticSample, observesPlayhead: diagnostics.canObserveMediaClock(on: layer))
                return
            }
            #endif
            diagnostics?.observe(.sample(sample))
        }
        return PlaybackRecoveryCoordinator(
            config: config,
            actions: actions,
            sample: { [weak host] in
                guard let host else { return nil }
                let recoverySample = host.currentPlaybackSample()
                // KSAV remains exempt from recovery sampling. Its playhead is
                // still useful for startup measurements without changing policy.
                if recoverySample == nil, let sample = host.currentPlaybackDiagnosticSample() {
                    observeSample(sample)
                }
                return recoverySample
            },
            observation: { [weak diagnostics] observation in
                if case .sample(let sample) = observation {
                    observeSample(sample)
                } else {
                    diagnostics?.observe(observation)
                }
            }
        )
    }
}

// MARK: - 采样 / 状态映射

public extension PlaybackRecoveryHost {

    func currentPlaybackDiagnosticSample() -> PlaybackSample? {
        #if canImport(KSPlayer)
        guard let player = watchedPlayerLayer?.player else { return nil }
        let playhead = player.currentPlaybackTime
        return PlaybackSample(
            bytesRead: player.dynamicInfo.bytesRead,
            playhead: playhead,
            buffered: max(0, player.playableTime - playhead),
            isPlaying: player.isPlaying
        )
        #else
        return nil
        #endif
    }

    /// 协调器 1Hz 采样源。
    /// KSAVPlayer 返回 nil(bytesRead 仅 segment 边界跳变会误判,且出错有清晰 .failed 走 fallback),
    /// 与旧 watchdog 的 KSAV 豁免一致。
    func currentPlaybackSample() -> PlaybackSample? {
        #if canImport(KSPlayer)
        guard let player = watchedPlayerLayer?.player else { return nil }
        if player is KSAVPlayer { return nil }
        let playhead = player.currentPlaybackTime
        return PlaybackSample(
            bytesRead: player.dynamicInfo.bytesRead,
            playhead: playhead,
            buffered: max(0, player.playableTime - playhead),
            isPlaying: player.isPlaying
        )
        #else
        return nil
        #endif
    }
}

/// 将 KSPlayer 的状态映射到恢复协调器的状态。
public func mapKSPlayerEngineState(_ state: KSPlayerState) -> PlaybackEngineState {
    switch state {
    case .initialized: return .initialized
    case .preparing: return .preparing
    case .readyToPlay: return .readyToPlay
    case .buffering: return .buffering
    case .bufferFinished: return .bufferFinished
    case .paused: return .paused
    case .playedToTheEnd: return .ended
    case .error: return .error
    @unknown default: return .initialized
    }
}
