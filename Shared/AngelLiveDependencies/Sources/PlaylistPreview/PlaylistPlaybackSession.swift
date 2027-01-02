#if canImport(KSPlayer)
import AngelLiveCore
import Foundation
import KSPlayer

extension PlaylistProgramme {
    var interval: DateInterval? {
        guard let end, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }
}

/// 每个播放窗口独立持有一个会话。状态消息串行送达，旧窗口退出不会解开其他窗口的订阅锁。
@MainActor
public final class PlaylistPlaybackSession {
    private let id = UUID()
    private let reader: KSPlaybackFrameReader

    private nonisolated static func isCurrent(_ identity: PreviewIdentity) async -> Bool {
        // 会话可能跨越账号切换、列表改址或删除。在读帧和编码后分别核验当前目录。
        let current = try? await PlaylistPlatformService.shared.cachedPreviewIdentity(for: identity.key)
        return current == identity
    }
    private let guide = PlaylistGuideCardModel()
    private var delivery: Task<Void, Never>?
    private var binding: Task<Void, Never>?
    private var priority: PreviewPlayback = .idle
    private var channel: PlaylistChannelID?
    private var original: URL?
    private var identity: PreviewIdentity?
    private var protectedContent = false

    public init() { reader = KSPlaybackFrameReader(isCurrent: Self.isCurrent) }

    isolated deinit { cancel() }

    public func starting() {
        reader.cancel()
        set(.starting)
    }

    public func assigned(_ room: LiveModel, line: LiveQualityModel, quality: LiveQualityDetail) {
        reset()
        channel = room.playlistChannel
        // 每条线路首项为原始 URL，后续清晰度可指向展开后的子清单。
        if channel != nil {
            original = line.qualitys.first.flatMap { URL(string: $0.url) }
            protectedContent = quality.decryption != nil || quality.playbackHints?.mediaTransform != nil
        }
        set(.starting)
    }

    public func changed(_ state: KSPlayerState) {
        if state != .bufferFinished { reader.cancel() }
        switch state {
        case .initialized, .preparing, .readyToPlay: set(.starting)
        case .buffering: set(.buffering)
        case .paused, .bufferFinished: set(.playing(instanceID: channel?.instanceID))
        case .playedToTheEnd, .error: set(.idle)
        @unknown default: break
        }
    }

    public func progress(_ time: TimeInterval, layer: KSPlayerLayer, foreground: Bool) {
        guard layer.player.isPlaying, time.isFinite, time > 0, layer.state == .bufferFinished else { return }
        set(.playing(instanceID: channel?.instanceID))
        guard let channel, let original, !protectedContent, foreground else { return }
        if binding == nil {
            binding = Task { [weak self, guide] in
                do {
                    let key = try await GuideSettingsStore.shared.previewKey(instanceID: channel.instanceID,
                                                                              roomID: channel.roomID)
                    let service = PlaylistPlatformService.shared
                    try Task.checkCancellation()
                    try await service.recordSuccessfulPreviewLine(for: key, originalURL: original)
                    guard let identity = try await service.cachedPreviewIdentity(for: key), !Task.isCancelled else { return }
                    self?.identity = identity
                    await guide.observe(channel)
                } catch {
                    if !Task.isCancelled { Logger.warning("播放线路预览暂不可用", category: .general) }
                }
            }
        }
        guard let identity else { return }
        let interval = guide.guide.current?.interval.flatMap { $0.contains(.now) ? $0 : nil }
        reader.update(.init(session: id, identity: identity, progress: time, programme: interval,
                            stable: true, foreground: foreground, audioOnly: layer.player.naturalSize == .zero),
                      layer: layer)
    }

    public func suspend() { reader.cancel() }

    public func cancel() {
        reset()
        set(.idle)
    }

    private func reset() {
        binding?.cancel()
        binding = nil
        reader.cancel()
        original = nil
        identity = nil
        channel = nil
    }

    private func set(_ value: PreviewPlayback) {
        guard value != priority else { return }
        priority = value
        delivery = Task { [previous = delivery, session = id.uuidString] in
            await previous?.value
            await PreviewScheduler.shared.setPlayback(value, session: session)
        }
    }
}
#endif
