#if canImport(KSPlayer)
import AngelLiveCore
import AVFoundation
import CoreImage
import Foundation
import KSPlayer

public struct PreviewPlaybackSample: Sendable {
    public let session: UUID
    public let identity: PreviewIdentity
    public let progress: TimeInterval
    public var programme: DateInterval?
    public var stable: Bool
    public var foreground: Bool
    public var protectedContent: Bool
    public var audioOnly: Bool
    public var reconnecting: Bool

    public init(session: UUID, identity: PreviewIdentity, progress: TimeInterval, programme: DateInterval? = nil,
                stable: Bool, foreground: Bool, protectedContent: Bool = false,
                audioOnly: Bool = false, reconnecting: Bool = false) {
        self.session = session
        self.identity = identity
        self.progress = progress
        self.programme = programme
        self.stable = stable
        self.foreground = foreground
        self.protectedContent = protectedContent
        self.audioOnly = audioOnly
        self.reconnecting = reconnecting
    }

    var eligible: Bool {
        progress.isFinite && progress >= 0 && stable && foreground && !protectedContent && !audioOnly && !reconnecting
    }
}

struct PlaybackSamplingGate {
    private var session: UUID?
    private var current: PreviewIdentity?
    private var first: (progress: TimeInterval, time: ContinuousClock.Instant)?
    private var lastProgress: TimeInterval = 0
    private var attempts: [ChannelKey: (at: ContinuousClock.Instant, start: Date?)] = [:]

    mutating func resetProgress() { first = nil }

    mutating func skipDisabledAttempt(_ event: PreviewPlaybackSample) {
        guard session == event.session, current == event.identity else { return }
        attempts[event.identity.key] = nil
        resetProgress()
    }

    mutating func take(_ event: PreviewPlaybackSample, now: ContinuousClock.Instant = .now) -> Bool {
        if session != event.session {
            session = event.session
            attempts.removeAll()
            first = nil
        }
        if current != event.identity || !event.eligible || event.progress < lastProgress {
            first = nil
            current = event.identity
        }
        guard event.eligible else { return false }
        defer { lastProgress = event.progress }
        guard let first else { first = (event.progress, now); return false }
        guard event.progress > lastProgress, event.progress - first.progress >= 3,
              first.time.duration(to: now) >= .seconds(3) else { return false }
        let start = event.programme?.start
        if let prior = attempts[event.identity.key] {
            let changed = start != nil && prior.start != nil && prior.start != start
            guard prior.at.duration(to: now) >= .seconds(changed ? 3 : 600) else { return false }
        }
        attempts[event.identity.key] = (now, start)
        return true
    }
}

@MainActor
public final class KSPlaybackFrameReader {
    private let store: PreviewSnapshotStore
    private let isCurrent: @Sendable (PreviewIdentity) async -> Bool
    private var gate = PlaybackSamplingGate()
    private var pending: Task<Void, Never>?
    private var current: PreviewPlaybackSample?

    public init(store: PreviewSnapshotStore = .shared,
                isCurrent: @escaping @Sendable (PreviewIdentity) async -> Bool = { _ in true }) {
        self.store = store
        self.isCurrent = isCurrent
    }
    deinit { pending?.cancel() }

    public func cancel() {
        pending?.cancel()
        pending = nil
        gate.resetProgress()
        current = nil
    }

    /// 由宿主已有播放状态和进度回调驱动，不安装定时采样器。
    public func update(_ event: PreviewPlaybackSample, layer: KSPlayerLayer) {
        guard event.eligible, let player = Self.playingBackend(layer) else { cancel(); return }
        if current?.identity != event.identity || current?.session != event.session ||
            current?.programme != event.programme {
            pending?.cancel()
            pending = nil
        }
        current = event
        guard pending == nil, gate.take(event) else { return }
        let owner = ObjectIdentifier(player)
        pending = Task { [weak self, weak layer, store, isCurrent] in
            defer { if !Task.isCancelled { self?.pending = nil } }
            let state = await store.state
            guard !Task.isCancelled, await isCurrent(event.identity) else { return }
            guard state.settings.saveWatchSnapshots, !state.paused else {
                self?.gate.skipDisabledAttempt(event)
                return
            }
            do {
                try await store.capture(event.identity, kind: .watchSnapshot, programme: event.programme,
                                        generation: state.purgeGeneration) { [weak layer] in
                    guard let frame = await Self.read(layer, owner: owner), !Task.isCancelled else { return nil }
                    let result = await PreviewImageEncoder.encode(frame)
                    guard await Self.stillPlaying(layer, owner: owner), await isCurrent(event.identity) else { return nil }
                    return result
                }
            } catch is CancellationError {
                return
            } catch {
                Logger.warning("Preview snapshot unavailable", category: .general)
            }
        }
    }

    private static func stillPlaying(_ layer: KSPlayerLayer?, owner: ObjectIdentifier) -> Bool {
        guard let layer, let player = playingBackend(layer) else { return false }
        return ObjectIdentifier(player) == owner
    }

    private static func playingBackend(_ layer: KSPlayerLayer) -> (any MediaPlayerProtocol)? {
        let root = layer.player
        guard let player = KSDanmakuAvoidanceFrameSource.videoBackend(root),
              root.isPlaying, player.isReadyToPlay, !root.isExternalPlaybackActive, !player.isExternalPlaybackActive,
              root.pipController?.isPictureInPictureActive != true,
              player.pipController?.isPictureInPictureActive != true else { return nil }
        if let av = player as? KSAVPlayer {
            guard !av.player.isExternalPlaybackActive, let item = av.player.currentItem, item.status == .readyToPlay,
                  case .loaded(false) = item.asset.status(of: .hasProtectedContent) else { return nil }
        }
        return player
    }

    private static func read(_ layer: KSPlayerLayer?, owner: ObjectIdentifier) async -> CIImage? {
        guard !Task.isCancelled, let layer, let player = playingBackend(layer),
              ObjectIdentifier(player) == owner else { return nil }
        if let me = player as? KSMEPlayer {
            let transform = KSDanmakuAvoidanceFrameSource.surfaceTransform(from: me.videoOutput, through: layer.player.view)
            guard let orientation = DanmakuSurfaceMapping.imageOrientation(for: transform),
                  let buffer = me.videoOutput.pixelBuffer?.cvPixelBuffer else { return nil }
            return PreviewImageEncoder.image(from: buffer).transformed(by: orientation)
        }
        guard let av = player as? KSAVPlayer, let item = av.player.currentItem,
              item.outputs.contains(where: { $0 is AVPlayerItemVideoOutput }) else { return nil }
        let result = await AVPreviewFrameExchange.next(for: item)
        return av.player.currentItem === item ? result : nil
    }
}

/// 只有实际输出的所有者调用 copyPixelBuffer。这里短暂订阅它已经读出的帧，绝不抢读。
@MainActor
public enum AVPreviewFrameExchange {
    private static var consumers: [ObjectIdentifier: [UUID: AsyncStream<CIImage>.Continuation]] = [:]

    public static func isRequested(for item: AVPlayerItem) -> Bool {
        consumers[ObjectIdentifier(item)] != nil
    }

    static func next(for item: AVPlayerItem) async -> CIImage? {
        let key = ObjectIdentifier(item)
        let id = UUID()
        let (stream, sink) = AsyncStream<CIImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
        consumers[key, default: [:]][id] = sink
        let expiry = Task {
            try await Task.sleep(for: .seconds(1))
            sink.finish()
        }
        defer {
            expiry.cancel()
            consumers[key]?[id] = nil
            if consumers[key]?.isEmpty == true { consumers[key] = nil }
        }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    public static func offer(_ buffer: CVPixelBuffer, from output: AVPlayerItemVideoOutput,
                             item: AVPlayerItem, orientation: CGAffineTransform) {
        guard let listeners = consumers[ObjectIdentifier(item)], item.outputs.contains(where: { $0 === output }) else {
            return
        }
        let image = PreviewImageEncoder.image(from: buffer).transformed(by: orientation)
        for sink in listeners.values { sink.yield(image); sink.finish() }
    }
}
#endif
