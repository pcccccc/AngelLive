#if canImport(KSPlayer)
import AVFoundation
import AVKit
import KSPlayer

enum SubtitleCaptureFailure: Error, Equatable {
    case protectedContent, noAudio, external, needsCompatibility, unavailable

    var message: String {
        switch self {
        case .protectedContent: "受保护的内容无法生成实时字幕。"
        case .noAudio: "当前内容没有可用的音轨。"
        case .external: "外部播放或画中画期间暂停实时字幕。"
        case .needsCompatibility: "当前系统需用兼容内核重新打开才能识别字幕，重开会中断播放。"
        case .unavailable: "无法获取当前播放的声音，实时字幕已暂停。"
        }
    }
}

enum SubtitleAudioRoute: Equatable {
    enum Source { case me, combined, follower, transformed, hls, file, unsupported }
    case me, combined, follower, transformed, samples, fileTap
    case unavailable(SubtitleCaptureFailure)

    static func resolve(_ source: Source, supportsSamples: Bool, protected: Bool,
                        external: Bool, hasAudio: Bool, allowsME: Bool) -> Self {
        if protected { return .unavailable(.protectedContent) }
        if external { return .unavailable(.external) }
        if !hasAudio { return .unavailable(.noAudio) }
        switch source {
        case .me: return .me
        case .combined: return .combined
        case .follower: return .follower
        case .transformed: return .transformed
        case .file: return .fileTap
        case .hls:
            if supportsSamples { return .samples }
            return .unavailable(allowsME ? .needsCompatibility : .unavailable)
        case .unsupported: return .unavailable(.unavailable)
        }
    }

    static func assetSource(url: URL, hasVariants: Bool, hlsHint: Bool) -> Source {
        let ext = url.pathExtension.lowercased()
        if hasVariants || ["m3u8", "m3u", "movpkg"].contains(ext) { return .hls }
        if url.isFileURL { return .file }
        guard ["https", "http"].contains(url.scheme?.lowercased()) else { return .unsupported }
        if ["mp4", "mov", "m4v", "m4a"].contains(ext) { return .file }
        return hlsHint ? .hls : .unsupported
    }
}

@available(iOS 26, macOS 26, tvOS 26, *)
@MainActor
final class PlayerAudioTap {
    let buffer = SubtitlePCMBuffer()
    private let layer: KSPlayerLayer
    private let player: any MediaPlayerProtocol
    private let options: KSOptions
    private var item: AVPlayerItem?
    private var output: AVPlayerItemOutput?
    private var fileTap: SubtitleFileAudioTap?
    private var receiver: SubtitleMEReceiver?
    private var audioTrack: AVAssetTrack?
    private var observations: [NSKeyValueObservation] = []
    private var notifications: [NSObjectProtocol] = []
    private var reader: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var stopped = false
    private var seeking = false
    private var initialTrack: Int32?
    private var audibleGroup: AVMediaSelectionGroup?
    private var initialSelection: AVMediaSelectionOption?
    private var initialItemID: ObjectIdentifier?
    var onInvalidate: (@MainActor (SubtitleCaptureFailure?) -> Void)?

    init(layer: KSPlayerLayer) {
        self.layer = layer
        player = layer.player
        options = layer.options
    }

    var playhead: TimeInterval { item?.currentTime().seconds ?? player.currentPlaybackTime }

    var isCurrent: Bool {
        !stopped && layer.player === player && layer.options === options &&
            (player as? KSAVPlayer)?.player.currentItem === item
    }

    private var isExternal: Bool {
        player.isExternalPlaybackActive || layer.isPictureInPictureActive ||
            (player as? KSAVPlayer)?.player.isExternalPlaybackActive == true
    }

    private var allowsME: Bool {
        options.playerTypes.contains { $0 == KSMEPlayer.self } && player.delegate is LiveKSPlayerCallbacks
    }

    /// A confirmation is bound to this exact AV item. Revalidate protection
    /// after the user has decided, without changing global engine preferences.
    func compatibilityAction() -> @MainActor () async -> Void {
        { [weak layer, weak item, weak player, weak options] in
            guard let item, let av = (player as? KSAVPlayer)?.player,
                  (try? await item.asset.load(.hasProtectedContent)) == false,
                  !Task.isCancelled, let layer, let player, layer.player === player,
                  let source = options as? PlayerOptions, layer.options === source,
                  av.currentItem === item, item.status == .readyToPlay,
                  !source.subtitleIsProtected, !av.isOutputObscuredDueToInsufficientExternalProtection,
                  !av.isExternalPlaybackActive, !player.isExternalPlaybackActive, !layer.isPictureInPictureActive,
                  source.playerTypes.contains(where: { $0 == KSMEPlayer.self }),
                  let callbacks = player.delegate as? LiveKSPlayerCallbacks else { return }
            let copy = source.mediaTransformSessionSnapshot()
            copy.playerTypes = [KSMEPlayer.self, KSAVPlayer.self]
            copy.isLive = source.isLive
            copy.isAutoPlay = player.isPlaying
            copy.startPlayRate = player.playbackRate
            if !source.subtitleIsLive, player.seekable, player.currentPlaybackTime.isFinite {
                copy.startPlayTime = max(0, player.currentPlaybackTime)
            }
            callbacks.reopen(layer, url: layer.url, options: copy)
        }
    }

    private var meItemID: ObjectIdentifier? {
        let me = (player as? KSMEPlayer) ?? (player as? MediaTransformPlayer)?.danmakuVideoBackend
        return me?.videoOutput.renderSource.map(ObjectIdentifier.init)
    }

    private var selectedTrackID: Int32? {
        if let item {
            return item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }?.assetTrack?.trackID
        }
        return player.tracks(mediaType: .audio).first(where: \.isEnabled)?.trackID
    }

    private var selectionChanged: Bool {
        if let audibleGroup {
            return item?.currentMediaSelection.selectedMediaOption(in: audibleGroup) != initialSelection
        }
        return selectedTrackID != initialTrack
    }

    func prepare() async throws -> SubtitleAudioRoute {
        let host = options as? PlayerOptions
        if host?.subtitleIsProtected == true || options.formatContextOptions["decryption_key"] != nil {
            throw SubtitleCaptureFailure.protectedContent
        }
        guard !isExternal else { throw SubtitleCaptureFailure.external }
        var source: SubtitleAudioRoute.Source
        var hasAudio = true
        if let av = (player as? KSAVPlayer)?.player {
            while av.currentItem == nil || av.currentItem?.status == .unknown {
                guard layer.player === player, !stopped else { throw CancellationError() }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let current = av.currentItem, current.status == .readyToPlay,
                  let asset = current.asset as? AVURLAsset else { throw SubtitleCaptureFailure.unavailable }
            item = current
            observe(av, item: current)
            guard try await !asset.load(.hasProtectedContent),
                  !av.isOutputObscuredDueToInsufficientExternalProtection else {
                throw SubtitleCaptureFailure.protectedContent
            }
            let variants = try await asset.load(.variants)
            source = SubtitleAudioRoute.assetSource(url: asset.url, hasVariants: !variants.isEmpty,
                                                    hlsHint: host?.subtitleIsHLS == true)
            if source == .file {
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                let selected = selectedTrackID
                audioTrack = tracks.first { $0.trackID == selected }
                hasAudio = audioTrack != nil
            } else if source == .hls {
                // A rendition can be selected without an AVAssetTrack on HLS.
                let group = try await asset.loadMediaSelectionGroup(for: .audible)
                if let group {
                    audibleGroup = group
                    initialSelection = current.currentMediaSelection.selectedMediaOption(in: group)
                    hasAudio = initialSelection != nil
                } else {
                    hasAudio = selectedTrackID != nil || variants.contains { $0.audioAttributes != nil }
                }
            }
        } else {
            if let dual = player as? DualStreamPlayer {
                source = dual.usesCombinedInput ? .combined : .follower
                receiver = dual.subtitleReceiver as? SubtitleMEReceiver
            } else if let transform = player as? MediaTransformPlayer {
                source = .transformed
                receiver = transform.subtitleReceiver as? SubtitleMEReceiver
            } else if player is KSMEPlayer {
                source = .me
                receiver = options.audioRecognizes.compactMap { $0 as? SubtitleMEReceiver }.first
            } else {
                throw SubtitleCaptureFailure.unavailable
            }
            hasAudio = selectedTrackID != nil || source == .follower
        }
        try Task.checkCancellation()
        guard isCurrent else { throw CancellationError() }
        initialTrack = selectedTrackID
        initialItemID = meItemID
        let supportsSamples: Bool
        if #available(iOS 27, macOS 27, tvOS 27, *) { supportsSamples = true }
        else { supportsSamples = false }
        let route = SubtitleAudioRoute.resolve(source, supportsSamples: supportsSamples, protected: false,
                                                external: isExternal, hasAudio: hasAudio, allowsME: allowsME)
        if case let .unavailable(reason) = route { throw reason }
        return route
    }

    func start(_ route: SubtitleAudioRoute) throws {
        guard isCurrent else { throw CancellationError() }
        guard !isExternal else { throw SubtitleCaptureFailure.external }
        switch route {
        case .samples:
            guard #available(iOS 27, macOS 27, tvOS 27, *), let item else { throw SubtitleCaptureFailure.unavailable }
            try startSamples(item)
        case .fileTap:
            guard let item, let audioTrack, audioTrack.trackID == selectedTrackID else {
                throw SubtitleCaptureFailure.noAudio
            }
            fileTap = try SubtitleFileAudioTap(item: item, track: audioTrack, buffer: buffer)
        case .me, .transformed, .combined, .follower:
            guard let receiver else { throw SubtitleCaptureFailure.unavailable }
            receiver.bind(buffer)
        case let .unavailable(failure): throw failure
        }
        monitor = Task { [weak self] in
            var playingTicks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, !stopped else { return }
                if !isCurrent || meItemID != initialItemID || selectionChanged {
                    onInvalidate?(nil)
                    return
                }
                if isExternal {
                    onInvalidate?(.external)
                    return
                }
                if player.playbackState == .seeking {
                    if !seeking { buffer.restart() }
                    seeking = true
                } else if seeking {
                    seeking = false
                    buffer.restart()
                }
                if !buffer.receivedAudio, player.isPlaying {
                    // One eight-second detection window of active playback.
                    playingTicks += 1
                    if playingTicks >= 80 {
                        onInvalidate?(.unavailable)
                        return
                    }
                }
            }
        }
    }

    private func observe(_ av: AVPlayer, item: AVPlayerItem) {
        let refresh: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !stopped else { return }
                onInvalidate?(nil)
            }
        }
        observations = [
            av.observe(\.currentItem, options: [.new]) { _, _ in refresh() },
            av.observe(\.isExternalPlaybackActive, options: [.new]) { _, _ in refresh() },
            item.observe(\.status, options: [.new]) { _, _ in refresh() },
            av.observe(\.isOutputObscuredDueToInsufficientExternalProtection, options: [.new]) { _, _ in refresh() }
        ]
        // Installing a file mix itself posts both notifications. Only a new
        // audio selection requires rebuilding it. The file tap reports stream
        // boundaries itself and host seeks retire the session before seeking.
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !stopped, monitor != nil, selectionChanged else { return }
                    onInvalidate?(nil)
                }
            },
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !stopped, output != nil || player.playbackState == .seeking else { return }
                    onInvalidate?(nil)
                }
            }
        ]
    }

    @available(iOS 27, macOS 27, tvOS 27, *)
    private func startSamples(_ item: AVPlayerItem) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw SubtitleCaptureFailure.unavailable
        }
        let configuration = AVPlayerItemSampleBufferOutputAudioConfiguration()
        configuration.requestedAudioFormat = format.formatDescription
        let samples = AVPlayerItemSampleBufferOutput(configuration: configuration)
        samples.suppressesPlayerRendering = false
        item.add(samples)
        output = samples
        guard item.outputs.contains(where: { $0 === samples }) else { throw SubtitleCaptureFailure.unavailable }
        // The sole nextSampleBuffer caller for this output. Pause prefetch at
        // 0.5 media seconds and resume at 0.2, including slow or paused playback.
        reader = Task { [weak self, buffer] in
            var highWater = false
            var end: TimeInterval?
            do {
                while !Task.isCancelled {
                    guard let self, isCurrent, !isExternal else { return }
                    if let end {
                        let lead = end - playhead
                        highWater = lead > (highWater ? 0.2 : 0.5)
                    }
                    if highWater || !player.isPlaying || buffer.isNearlyFull {
                        try await Task.sleep(for: .milliseconds(20))
                        continue
                    }
                    guard let packet = await samples.nextSampleBuffer() else {
                        if !Task.isCancelled { onInvalidate?(.unavailable) }
                        return
                    }
                    try Task.checkCancellation()
                    guard isCurrent, !isExternal else { return }
                    if packet.sequenceWasRestarted { end = nil }
                    if let stamp = try packet.sampleBuffer.withUnsafeSampleBuffer({ sample in
                        try buffer.copySample(sample, sequenceWasRestarted: packet.sequenceWasRestarted)
                    }) { end = stamp }
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { self?.onInvalidate?(.unavailable) }
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        buffer.retire()
        onInvalidate = nil
        receiver?.unbind(buffer)
        reader?.cancel()
        monitor?.cancel()
        observations.forEach { $0.invalidate() }
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        if let output { item?.remove(output) }
        fileTap?.stop()
        reader = nil
        monitor = nil
        output = nil
        fileTap = nil
    }
}
#endif
