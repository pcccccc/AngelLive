import Foundation
import Observation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

extension RoomInfoViewModel {
    // MARK: - KSPlayer

    func bindCallbacks(for fence: PlaybackCallbackFence) {
        guard sourceSession.accepts(fence) else { return }
        mediaFence = fence
        livePlayerCallbacks.diagnostics = playbackDiagnostics
        if let layer = playerCoordinator.playerLayer { livePlayerCallbacks.bind(to: layer) }
        livePlayerCallbacks.onPlaybackTime = { [weak self] layer, time, _ in
            guard let self, self.accepts(layer, fence: fence) else { return }
            self.playbackDiagnostics.observeMediaTime(time, on: layer)
            self.previewSession.progress(time, layer: layer, foreground: !self.playbackDiagnosticsSuspended)
        }
        playerCoordinator.onStateChanged = { [weak self] layer, state in
            self?.handleState(layer, state: state, fence: fence)
        }
        playerCoordinator.onFinish = { [weak self] layer, error in
            self?.handleFinish(layer, error: error, fence: fence)
        }

        guard !isTVUIAuditFixture, DirectStreamPlatformIdentity.isDirectStream(fence.room.liveType) else { return }
        // The media delegate and the recovery sampler can both observe the first advance.
        let markStarted: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.sourceSession.accepts(fence), self.hasObservedPlaybackProgress else { return }
                await self.sourceSession.markPlaybackStartedIfNeeded()
            }
        }
        if playbackDiagnostics.hasCurrentSourceProgress {
            markStarted()
        } else {
            withObservationTracking {
                _ = playbackDiagnostics.hasCurrentSourceProgress
            } onChange: { markStarted() }
        }
    }

    func mountPlayer(_ coordinator: KSVideoPlayer.Coordinator) {
        guard coordinator === playerCoordinator, let fence = mediaFence, sourceSession.accepts(fence),
              let layer = coordinator.playerLayer, layer.url == currentPlayURL else { return }
        livePlayerCallbacks.bind(to: layer)
        recoveryCoordinator.start()
        layer.play()
    }

    private func accepts(_ layer: KSPlayerLayer, fence: PlaybackCallbackFence) -> Bool {
        sourceSession.accepts(fence) && playerCoordinator.playerLayer === layer
            && layer.url == currentPlayURL && livePlayerCallbacks.isBound(to: layer)
    }

    private func handleState(_ layer: KSPlayerLayer, state: KSPlayerState, fence: PlaybackCallbackFence) {
        guard sourceSession.accepts(fence), playerCoordinator.playerLayer === layer,
              layer.url == currentPlayURL else { return }
        // KSPlayer can replace its sender when it falls back to a second engine.
        livePlayerCallbacks.bind(to: layer)
        let engineState = mapKSPlayerEngineState(state)
        playbackDiagnostics.engineStateChanged(engineState, isPlaying: layer.player.isPlaying)
        playbackDiagnostics.observeMediaState(state, on: layer)
        previewSession.changed(state)
        isPlaying = layer.player.isPlaying
        userPaused = !isPlaying
        if state == .paused { showControlView = true }
        if isPlaying {
            let player = layer.player
            Task { @MainActor [weak self, weak layer, weak player] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, let layer, self.accepts(layer, fence: fence),
                      layer.player === player, layer.player.isPlaying else { return }
                self.showControlView = false
            }
        }
        if state == .readyToPlay, let start = sourceSession.currentQuality?.playbackHints?.startPositionSeconds,
           start > 0 {
            livePlayerCallbacks.seekToStartPosition(TimeInterval(start), on: layer)
        }
        // KSPlayer follows .playedToTheEnd with finish(nil). Classify that pair once.
        if state != .playedToTheEnd { recoveryCoordinator.stateChanged(engineState) }
    }

    func handleFinish(_ layer: KSPlayerLayer, error: Error?, fence: PlaybackCallbackFence) {
        guard accepts(layer, fence: fence) else { return }
        let classification = KSPlayerRetryClassifier.classify(error)
        guard classification != .cancelled else { return }
        if resolvingWithMedia {
            if pendingPlayerFinish?.player !== layer.player || pendingPlayerFinish?.error == nil || error != nil {
                pendingPlayerFinish = (layer.player, error, fence)
            }
            return
        }
        switch classification {
        case .cancelled:
            return
        case .streamEnded:
            if let error, error.isNotLive {
                sourceSession.reportPlaybackFailure(error, for: fence)
            } else {
                recoveryCoordinator.finished(error: nil)
            }
        case .transientNetworkIO:
            recoveryCoordinator.finished(error: error)
        case .authenticationRequired:
            guard let error else { return }
            if !error.isAuthRequired, let platform = SandboxPluginCatalog.platform(for: fence.room.liveType),
               !DirectStreamPlatformIdentity.isDirectStream(fence.room.liveType),
               !PlaylistPlatformIdentity.isPlaylist(fence.room.liveType) {
                sourceSession.reportPlaybackFailure(
                    PluginAuthenticationRequiredError(pluginIDs: [platform.pluginId]), for: fence
                )
            } else {
                sourceSession.reportPlaybackFailure(error, for: fence)
            }
        case .fatalDecode, .unknown:
            if let error { checkLiveStatusOnError(error: error, fence: fence) }
        }
    }

    @MainActor func togglePlayPause() {
        if userPaused {
            playerCoordinator.playerLayer?.play()
            userPaused = false
        } else {
            playerCoordinator.playerLayer?.pause()
            userPaused = true
        }
    }

}

// MARK: - Playback recovery

extension RoomInfoViewModel: PlaybackRecoveryHost {
    var activeMediaFence: PlaybackCallbackFence? {
        guard let mediaFence, sourceSession.accepts(mediaFence), !resolvingWithMedia,
              currentError == nil, !isLiveEnded else { return nil }
        return mediaFence
    }

    var watchedPlayerLayer: KSPlayerLayer? {
        guard let fence = activeMediaFence, let layer = playerCoordinator.playerLayer,
              accepts(layer, fence: fence) else { return nil }
        return layer
    }

    func samplePlayback() -> PlaybackSample? {
        guard let layer = watchedPlayerLayer else { return nil }
        let recovery = currentPlaybackSample()
        // KSAV is exempt from stall detection but still provides a diagnostic clock.
        if let sample = recovery ?? currentPlaybackDiagnosticSample() {
            playbackDiagnostics.observeMediaTime(sample.playhead, on: layer)
            playbackDiagnostics.observeSample(sample, observesPlayhead: false)
        }
        return recovery
    }

    func refreshPlayback() {
        refreshPlayback(reportFailure: false)
    }

    func refreshForRecovery() {
        guard activeMediaFence != nil else { return }
        refreshPlayback(reportFailure: false)
    }

    func nextCdnIndex() -> Int? {
        guard let args = currentRoomPlayArgs, args.count > 1 else { return nil }
        return (currentCdnIndex + 1) % args.count
    }

    func changePlayUrl(cdnIndex: Int, urlIndex: Int) {
        guard activeMediaFence != nil, let args = currentRoomPlayArgs else { return }
        let target = RoomPlaybackResolver.automaticSelection(
            in: args, preferredCdnIndex: cdnIndex, preferredQualityIndex: urlIndex, allowsOtherCDN: false
        )
        let operation = selectionOperation(cdn: target.cdnIndex, quality: target.qualityIndex, automatic: true)
        let task = SupportDiagnosticContext.$operationID.withValue(operation) {
            sourceSession.applyResolvedPlayArgs(args, preferredSelection: (target.cdnIndex, target.qualityIndex))
        }
        monitorRetainedMedia(during: task)
    }

    func checkLiveStatusOnError(error: Error) {
        guard let fence = activeMediaFence else { return }
        checkLiveStatusOnError(error: error, fence: fence)
    }

    private func checkLiveStatusOnError(error: Error, fence: PlaybackCallbackFence) {
        guard sourceSession.accepts(fence) else { return }
        if case .recovering = recoveryCoordinator.phase { return }
        let room = fence.room
        statusCheckTask?.cancel()
        statusCheckTask = Task { @MainActor [weak self] in
            let offline: Bool
            do {
                try Task.checkCancellation()
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId, userId: room.userId, liveType: room.liveType
                )
                offline = state == .close || state == .unknow
            } catch is CancellationError {
                return
            } catch {
                offline = error.isNotLive
            }
            guard let self, self.sourceSession.accepts(fence) else { return }
            if offline {
                self.sourceSession.reportPlaybackFailure(
                    LiveParsePluginError.standardized(.init(code: .notLive, message: "主播已下播")), for: fence
                )
            } else {
                self.sourceSession.reportPlaybackFailure(error, for: fence)
            }
        }
    }
}
