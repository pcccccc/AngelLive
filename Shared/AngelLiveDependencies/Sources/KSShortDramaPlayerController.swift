#if canImport(KSPlayer)
import Foundation
import Observation
import AngelLiveCore
import KSPlayer
import KSPlayerUI

/// Shared short-drama player ownership, confirmed seeking, and progress restoration.
@MainActor
@Observable
public final class KSShortDramaPlayerController {
    public private(set) var coordinator: KSVideoPlayer.Coordinator?
    public private(set) var playbackID: UUID?
    @ObservationIgnored private var resolvedURL: URL?
    @ObservationIgnored private var pendingRestart: PendingRestart?
    @ObservationIgnored private var activeSeek: UUID?
    @ObservationIgnored private weak var clockPlayer: (any MediaPlayerProtocol)?
    @ObservationIgnored private var previousClockPosition: TimeInterval?
    @ObservationIgnored private var lastClockAdvance: ContinuousClock.Instant?
    @ObservationIgnored private var reportedClockReady = false
    @ObservationIgnored private var notifiedClockAdvance = false
    @ObservationIgnored private var previousOnPlay: ((TimeInterval, TimeInterval) -> Void)?
    @ObservationIgnored private var restorationTask: Task<Void, Never>?
    private let waitForMetadataUpdate: @MainActor () async throws -> Void
    private var pendingRestore: PendingRestore?
    private var failedPlaybackID: UUID?

    private struct PendingRestore {
        let playbackID: UUID
        let position: Double
        var phase = Phase.pending
        var reachedEnd = false

        enum Phase {
            case pending, waitingForPlayable, waitingForSeekMetadata, restoring
        }
    }

    private enum RestorationResult {
        case restored, seekFailed, seekUnavailable
    }

    private struct PendingRestart {
        let token: UUID
        let playbackID: UUID
        let layer: KSPlayerLayer
        let continuation: CheckedContinuation<Bool, Never>
        var didBecomeReady = false
    }

    public enum PlaybackFinishDisposition {
        case ignored
        case forward(Error?)
    }

    public struct PlaybackStatus: Equatable, Sendable {
        public let isPlaying: Bool
        public let isPreparing: Bool

        public static let preparing = Self(isPlaying: false, isPreparing: true)
    }

    public convenience init() {
        self.init(waitForMetadataUpdate: { try await Task.sleep(for: .seconds(1)) })
    }

    init(waitForMetadataUpdate: @escaping @MainActor () async throws -> Void) {
        self.waitForMetadataUpdate = waitForMetadataUpdate
    }

    public func attach(
        _ coordinator: KSVideoPlayer.Coordinator, playbackID: UUID, url: URL,
        resumePosition: Double?, desiredPlayback: Bool
    ) {
        let changesOwner = self.playbackID != playbackID || self.coordinator !== coordinator
        if changesOwner {
            if self.coordinator !== coordinator { previousOnPlay = coordinator.onPlay }
            activeSeek = nil
            resetClockObservation()
            reportedClockReady = false
            notifiedClockAdvance = false
            restorationTask?.cancel()
            restorationTask = nil
            pendingRestore = resumePosition.map { PendingRestore(playbackID: playbackID, position: $0) }
            completeRestart(succeeded: false)
            failedPlaybackID = nil
        }
        self.coordinator = coordinator
        self.playbackID = playbackID
        wantsPlayback = desiredPlayback
        resolvedURL = url
        if changesOwner {
            coordinator.onPlay = { [weak self, weak coordinator, previousOnPlay] time, duration in
                guard let self, let coordinator, self.coordinator === coordinator, self.playbackID == playbackID else { return }
                previousOnPlay?(time, duration)
                guard self.coordinator === coordinator, self.playbackID == playbackID,
                      let layer = coordinator.playerLayer, !notifiedClockAdvance,
                      let refresh = coordinator.onStateChanged,
                      clockIsAdvancing(in: layer) else { return }
                // A ready/buffering layer can keep sending time without another state
                // event. Refresh the host with the real state as soon as its clock moves.
                notifiedClockAdvance = true
                refresh(layer, layer.state)
            }
        }
        if let layer = coordinator.playerLayer, layer.state == .initialized {
            // KSPlayer does not prepare when initialized with isAutoPlay=false.
            // Prepare explicitly while the independent restore hold keeps decoding paused.
            if pendingRestore != nil || !wantsPlayback { layer.pause() }
            layer.prepareToPlay()
        }
        if let layer = coordinator.playerLayer { _ = clockIsAdvancing(in: layer) }
    }

    public private(set) var wantsPlayback = true

    public func setDesiredPlayback(_ wantsPlayback: Bool, applyImmediately: Bool = true) {
        if !wantsPlayback { resetClockObservation() }
        self.wantsPlayback = wantsPlayback
        guard applyImmediately else { return }
        if wantsPlayback { play() } else { pause() }
    }

    public func release(_ coordinator: KSVideoPlayer.Coordinator, playbackID: UUID) {
        // An outgoing surface can disappear after the next coordinator has attached.
        // Release only its own layer; clear current state only for the matching owner.
        if self.coordinator === coordinator {
            guard self.playbackID == playbackID else { return }
            activeSeek = nil
            resetClockObservation()
            completeRestart(succeeded: false)
            restorationTask?.cancel()
            restorationTask = nil
            pendingRestore = nil
            self.coordinator = nil
            self.playbackID = nil
            resolvedURL = nil
            failedPlaybackID = nil
            previousOnPlay = nil
        }
        // resetPlayer releases its layer once; an extra stop can assert in Metal.
        if coordinator.playerLayer != nil { coordinator.resetPlayer() }
    }

    public func pause() {
        resetClockObservation()
        wantsPlayback = false
        coordinator?.playerLayer?.pause()
    }

    public func play() {
        guard failedPlaybackID == nil else { return }
        wantsPlayback = true
        guard pendingRestart == nil, pendingRestore == nil else { return }
        coordinator?.playerLayer?.play()
    }

    public func stop() {
        wantsPlayback = false
        if let coordinator, let playbackID {
            release(coordinator, playbackID: playbackID)
        }
    }

    public func setRate(_ rate: Float) {
        coordinator?.playbackRate = rate
    }

    public func seek(to time: Double, playbackID: UUID) async -> Bool {
        return await seek(to: time, playbackID: playbackID, restoring: false)
    }

    private func seek(to time: Double, playbackID: UUID, restoring: Bool) async -> Bool {
        guard self.playbackID == playbackID, pendingRestart == nil, failedPlaybackID == nil,
              let layer = coordinator?.playerLayer,
              layer.player.duration.isFinite, layer.player.duration > 0,
              layer.player.seekable else { return false }
        let player = layer.player
        // A seek may publish its target before its completion. Only later playing
        // samples on this surface can establish forward progress again.
        let seekID = UUID()
        activeSeek = seekID
        resetClockObservation()
        defer {
            if activeSeek == seekID {
                activeSeek = nil
                resetClockObservation()
            }
        }
        layer.options.isAccurateSeek = true
        // KSPlayerLayer skips seeks under one second. Exact endpoint requests must
        // reach the player, including a seek from 00:00.5 back to zero.
        let target = min(max(time, 0), player.duration)
        let renderer = restoring && target < player.duration && player is KSMEPlayer
            && player.tracks(mediaType: .video).contains(where: \.isEnabled)
            ? player.view as? MetalPlayView : nil
        func ownsSeek() -> Bool {
            !Task.isCancelled && activeSeek == seekID && self.playbackID == playbackID
                && coordinator?.playerLayer === layer && layer.player === player
        }
        let fps = Double(player.nominalFrameRate)
        let finalFrameInterval = renderer != nil && fps.isFinite && fps > 0 && target > player.duration - 1 / fps
        #if os(iOS)
        let timeout = PlaybackTuning.startupTimeoutPhone
        #else
        let timeout = PlaybackTuning.startupTimeoutDesktopTV
        #endif
        let deadline = ContinuousClock.now + .seconds(timeout)
        let bufferedToEndBeforeSeek = renderer != nil && player.playableTime >= player.duration
        if let renderer, finalFrameInterval || bufferedToEndBeforeSeek {
            // Demux EOF makes a short clip playable before its first frame is decoded.
            // Seeking then flushes the decoder and uses the unprimed, whole-second clock.
            while renderer.pixelBuffer == nil {
                guard ownsSeek(), player.isReadyToPlay, ContinuousClock.now < deadline else { return false }
                if player.loadState == .playable { renderer.readNextFrame() }
                if renderer.pixelBuffer != nil { break }
                do { try await Task.sleep(for: .seconds(layer.options.playbackTimeInterval)) } catch { return false }
            }
            guard ownsSeek() else { return false }
        }
        let previousFrame = renderer?.pixelBuffer
        let succeeded = await withCheckedContinuation { continuation in
            player.seek(time: target) { finished in continuation.resume(returning: finished) }
        }
        guard ownsSeek() else { return false }
        if succeeded {
            guard let renderer else { return true }
            // Accurate KSME seeks confirm demuxing before the decoder can present the
            // target frame. Keep the restore hold until the paused renderer catches up.
            layer.pause()
            while ownsSeek(), player.isReadyToPlay, ContinuousClock.now < deadline {
                if player.loadState == .playable {
                    if renderer.pixelBuffer == nil || renderer.pixelBuffer === previousFrame {
                        renderer.readNextFrame()
                    }
                    if let frame = renderer.pixelBuffer, frame !== previousFrame { return ownsSeek() }
                }
                if finalFrameInterval {
                    let reachedTarget = abs(player.currentPlaybackTime - target) <= 1 / fps
                    let bufferedToEnd = player.playableTime >= player.duration
                    // At EOF the capacity timer can stop with playableTime reset to
                    // the bookmark. Only this seek's own prior full buffer counts.
                    if layer.state == .playedToTheEnd,
                       bufferedToEnd || (bufferedToEndBeforeSeek && player.playableTime >= target) {
                        pendingRestore?.reachedEnd = reachedTarget
                        return reachedTarget
                    }
                    if player.loadState == .playable && bufferedToEnd && reachedTarget { return true }
                }
                do { try await Task.sleep(for: .seconds(layer.options.playbackTimeInterval)) } catch { return false }
            }
            return false
        }
        guard target == 0,
              layer.player is KSMEPlayer || layer.player is DualStreamPlayer,
              let resolvedURL else { return false }

        // A failed exact-zero seek can land before a valid HLS start; reopen this same resolved
        // resource once, without changing its UUID, surface, options or episode selection.
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, self.playbackID == playbackID,
                      coordinator?.playerLayer === layer else {
                    continuation.resume(returning: false)
                    return
                }
                pendingRestart = PendingRestart(
                    token: token, playbackID: playbackID, layer: layer, continuation: continuation
                )
                layer.pause()
                layer.options.startPlayTime = 0
                layer.options.startPlayTimePercentage = 0
                if layer.player is DualStreamPlayer {
                    layer.player.replace(url: resolvedURL, options: layer.options)
                } else {
                    layer.replace(playerItem: MEPlayerItem(io: .left(resolvedURL), options: layer.options), options: layer.options)
                }
                // replace resets the player's playback state; keep decoding paused from the
                // new beginning until this request's ready + playable state has been observed.
                layer.pause()
                layer.prepareToPlay()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.completeRestart(token: token, succeeded: false)
            }
        }
    }

    public func isSeekable(for playbackID: UUID?) -> Bool {
        guard let playbackID,
              playbackID == self.playbackID,
              failedPlaybackID == nil, pendingRestart == nil, pendingRestore == nil,
              let player = coordinator?.playerLayer?.player else { return false }
        return player.seekable && player.duration.isFinite && player.duration > 0
    }

    public func synchronize(layer: KSPlayerLayer, state: KSPlayerState, playbackID: UUID? = nil) {
        guard coordinator?.playerLayer === layer, playbackID == nil || playbackID == self.playbackID else { return }
        switch state {
        case .paused, .error, .playedToTheEnd:
            resetClockObservation()
        case .initialized, .preparing:
            if layer.player.playbackState != .playing { resetClockObservation() }
        case .readyToPlay, .buffering, .bufferFinished:
            break
        @unknown default:
            resetClockObservation()
        }
        if let restore = pendingRestore, restore.playbackID == self.playbackID {
            if state == .error {
                failPendingRestoration()
                return
            }
            if restore.phase == .waitingForSeekMetadata,
               !layer.player.isReadyToPlay || layer.player.loadState != .playable {
                pendingRestore?.phase = .waitingForPlayable
            }
            layer.pause()
            return
        }
        if let pending = pendingRestart, pending.layer === layer, pending.playbackID == self.playbackID {
            if state == .error {
                failedPlaybackID = pending.playbackID
                wantsPlayback = false
                completeRestart(token: pending.token, succeeded: false)
                layer.pause()
                return
            }
            if state == .readyToPlay {
                pendingRestart?.didBecomeReady = true
            }
            layer.pause()
            if let current = pendingRestart, current.token == pending.token,
               current.didBecomeReady, layer.player.loadState == .playable,
               layer.player.playbackState == .paused {
                completeRestart(token: current.token, succeeded: true)
            }
            return
        }
        guard failedPlaybackID == nil else { return }
        if wantsPlayback {
            if (state == .readyToPlay || state == .paused), !layer.player.isPlaying {
                layer.play()
            }
        } else if layer.player.isPlaying {
            layer.pause()
        }
    }

    public func playbackHasFailed(for playbackID: UUID) -> Bool {
        failedPlaybackID == playbackID
    }

    public func isRestoring(for playbackID: UUID) -> Bool {
        pendingRestore?.playbackID == playbackID
    }

    public func restoreIfPossible(model: ShortDramaPlaybackModel, onReady: @escaping (UUID) -> Void) {
        // The hosts already poll this entry while waiting for restoration. A layer
        // may never emit bufferFinished even though the current episode is playing.
        if !reportedClockReady, let id = model.playback?.id, id == playbackID,
           let layer = coordinator?.playerLayer, clockIsAdvancing(in: layer) {
            reportedClockReady = true
            onReady(id)
        }
        restoreIfPossible(
            matchesPlayback: { [weak model] in model?.playback?.id == $0 },
            settleRestoration: { [weak model] id, target, duration, result, resume in
                // The short-drama model already holds history writes until a confirmed seek.
                // Its failed-seek entry tears down playback for retry after an actual seek error.
                guard result != .seekUnavailable else { return }
                await model?.restorationCompleted(id: id, position: target, duration: duration,
                                                  succeeded: result == .restored, resumePlayback: resume)
            },
            hasFinished: { [weak model] in model?.hasFinished ?? true },
            onReady: onReady
        )
    }

    func restoreIfPossible(
        matchesPlayback: @escaping (UUID) -> Bool,
        finishRestoration: @escaping (UUID, Double, Double, Bool, Bool) async -> Void,
        hasFinished: @escaping () -> Bool,
        onReady: @escaping (UUID) -> Void
    ) {
        restoreIfPossible(
            matchesPlayback: matchesPlayback,
            settleRestoration: { id, target, duration, result, resume in
                await finishRestoration(id, target, duration, result == .restored, resume)
            },
            hasFinished: hasFinished,
            onReady: onReady
        )
    }

    private func restoreIfPossible(
        matchesPlayback: @escaping (UUID) -> Bool,
        settleRestoration: @escaping (UUID, Double, Double, RestorationResult, Bool) async -> Void,
        hasFinished: @escaping () -> Bool,
        onReady: @escaping (UUID) -> Void,
        metadataGraceElapsed: Bool = false
    ) {
        guard let restore = pendingRestore, restore.phase != .restoring,
              playbackID == restore.playbackID, matchesPlayback(restore.playbackID),
              let layer = coordinator?.playerLayer else { return }
        let playable = layer.player.isReadyToPlay && layer.player.loadState == .playable
        let duration = layer.player.duration
        let canSeek = layer.player.seekable && duration.isFinite && duration > 0
        if !playable || (!canSeek && !metadataGraceElapsed) {
            // A paused layer can stay .paused as load state and seekable ranges arrive.
            // Re-read the player even when it never publishes another layer-state change.
            let phase: PendingRestore.Phase = playable ? .waitingForSeekMetadata : .waitingForPlayable
            guard restore.phase != phase || restorationTask == nil else { return }
            restorationTask?.cancel()
            pendingRestore?.phase = phase
            restorationTask = Task { @MainActor [weak self, weak layer, waitForMetadataUpdate] in
                do { try await waitForMetadataUpdate() } catch { return }
                guard !Task.isCancelled, let self, let layer, coordinator?.playerLayer === layer,
                      playbackID == restore.playbackID else { return }
                restorationTask = nil
                // A loading transition observed during this wait invalidates its grace period.
                let elapsed = pendingRestore?.phase == .waitingForSeekMetadata
                restoreIfPossible(matchesPlayback: matchesPlayback, settleRestoration: settleRestoration,
                                  hasFinished: hasFinished, onReady: onReady, metadataGraceElapsed: elapsed)
            }
            return
        }
        restorationTask?.cancel()
        pendingRestore?.phase = .restoring
        let target = canSeek ? min(restore.position, duration) : restore.position
        restorationTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, playbackID == restore.playbackID,
                  coordinator?.playerLayer === layer, matchesPlayback(restore.playbackID) else { return }
            let result: RestorationResult
            if canSeek {
                let succeeded = await seek(to: target, playbackID: restore.playbackID, restoring: true)
                result = succeeded ? .restored : .seekFailed
            } else {
                result = .seekUnavailable
            }
            guard !Task.isCancelled, playbackID == restore.playbackID,
                  matchesPlayback(restore.playbackID),
                  coordinator?.playerLayer === layer,
                  pendingRestore?.playbackID == restore.playbackID else { return }
            let reachedEnd = pendingRestore?.reachedEnd == true
            layer.pause()
            await settleRestoration(restore.playbackID, reachedEnd ? duration : target, duration, result, wantsPlayback)
            guard result != .seekFailed, !Task.isCancelled, matchesPlayback(restore.playbackID),
                  playbackID == restore.playbackID, coordinator?.playerLayer === layer else { return }
            // A confirmed endpoint that did not advance is terminal for this instance.
            // Clear intent before releasing the restore hold so late paused/ready callbacks
            // cannot restart it; an already-selected next UUID keeps its inherited intent.
            if reachedEnd || hasFinished() { pause() }
            restorationTask = nil
            pendingRestore = nil
            reportedClockReady = true
            onReady(restore.playbackID)
            if wantsPlayback, !hasFinished(), matchesPlayback(restore.playbackID),
               playbackID == restore.playbackID, coordinator?.playerLayer === layer { layer.play() }
        }
    }

    public func handlePlaybackFinished(
        layer: KSPlayerLayer, playbackID: UUID, error: Error?
    ) -> PlaybackFinishDisposition {
        guard self.playbackID == playbackID, coordinator?.playerLayer === layer else { return .ignored }
        // Seek-related EOF is ambiguous until restoration confirms its target. A successful
        // endpoint restore is settled by the model once; an interior target discards old EOF.
        if pendingRestore?.playbackID == playbackID {
            if error == nil {
                layer.pause()
                return .ignored
            }
            failPendingRestoration()
        }
        if let pending = pendingRestart, pending.layer === layer, pending.playbackID == playbackID {
            // The old item's EOF may already be queued when replace detaches its delegate.
            // A nil finish cannot identify a failure of the new item; keep waiting for its
            // own ready/playable state instead of failing or completing the episode.
            guard error != nil else {
                layer.pause()
                return .ignored
            }
            failedPlaybackID = playbackID
            wantsPlayback = false
            completeRestart(token: pending.token, succeeded: false)
            layer.pause()
        }
        if failedPlaybackID == playbackID, error == nil { return .ignored }
        return .forward(error)
    }

    private func failPendingRestoration() {
        failedPlaybackID = playbackID
        wantsPlayback = false
        restorationTask?.cancel()
        restorationTask = nil
        pendingRestore = nil
        completeRestart(succeeded: false)
    }

    private func completeRestart(token: UUID? = nil, succeeded: Bool) {
        guard let pending = pendingRestart, token == nil || pending.token == token else { return }
        pendingRestart = nil
        pending.continuation.resume(returning: succeeded)
    }

    private func resetClockObservation() {
        clockPlayer = nil
        previousClockPosition = nil
        lastClockAdvance = nil
    }

    private func clockIsAdvancing(in layer: KSPlayerLayer) -> Bool {
        guard coordinator?.playerLayer === layer else { return false }
        let player = layer.player
        if clockPlayer !== player {
            resetClockObservation()
            clockPlayer = player
        }
        let position = player.currentPlaybackTime
        guard wantsPlayback, pendingRestore == nil, pendingRestart == nil, activeSeek == nil,
              failedPlaybackID == nil, player.isReadyToPlay, player.playbackState == .playing,
              layer.state != .error, layer.state != .playedToTheEnd, position.isFinite, position >= 0 else {
            resetClockObservation()
            return false
        }
        let now = ContinuousClock.now
        if let previousClockPosition, position > previousClockPosition {
            lastClockAdvance = now
        } else if position != previousClockPosition {
            lastClockAdvance = nil
        }
        previousClockPosition = position
        // Hosts poll at 250–300 ms. A single missed poll or decoder tick must not
        // relight the spinner; recheck within the shared playback sampling heartbeat.
        guard let lastClockAdvance else { return false }
        return lastClockAdvance.duration(to: now) <= .seconds(PlaybackTuning.tickInterval)
    }

    public func playbackStatus(for id: UUID?) -> PlaybackStatus {
        guard let id, id == playbackID, pendingRestore == nil, pendingRestart == nil, activeSeek == nil,
              let layer = coordinator?.playerLayer else { return .preparing }
        let playing = layer.player.isPlaying
        let playable = layer.player.loadState == .playable
        let advancing = clockIsAdvancing(in: layer)
        let preparing = switch layer.state {
        case .initialized, .preparing:
            !advancing
        case .bufferFinished, .paused, .playedToTheEnd, .error:
            false
        case .buffering:
            !(playing && playable || advancing)
        case .readyToPlay:
            !playable && !advancing
        @unknown default:
            !playable && !advancing
        }
        return .init(isPlaying: wantsPlayback && (playing || layer.state == .bufferFinished || advancing),
                     isPreparing: preparing)
    }

    public func timeSample(for playbackID: UUID?) -> (current: Double, duration: Double)? {
        guard let playbackID,
              playbackID == self.playbackID,
              pendingRestore == nil, pendingRestart == nil, activeSeek == nil, failedPlaybackID == nil,
              let layer = coordinator?.playerLayer, layer.player.isReadyToPlay else { return nil }
        let player = layer.player
        let advancing = clockIsAdvancing(in: layer)
        guard player.loadState == .playable || advancing else { return nil }
        return (player.currentPlaybackTime, player.duration)
    }
}
#endif
