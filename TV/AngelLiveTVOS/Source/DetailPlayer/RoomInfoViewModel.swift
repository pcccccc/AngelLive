//
//  RoomInfoStore.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/1/2.
//

import Foundation
import Observation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

@MainActor @Observable
final class RoomInfoViewModel {
    let subtitlePlayback = LiveSubtitlePlaybackState()
    let appViewModel: AppState
    var roomList: [LiveModel] = []
    var currentRoomIsLiked = false
    var currentRoomLikeLoading = false

    // Favorites update liveState on this display copy. Playback identity belongs to the session.
    var currentRoom: LiveModel
    @ObservationIgnored private lazy var sourceSession = makeSourceSession()
    var currentRoomPlayArgs: [LiveQualityModel]? { sourceSession.playArgs }
    var currentCdnIndex: Int { sourceSession.currentCDNIndex }
    var currentQualityIndex: Int { sourceSession.currentQualityIndex }
    var currentPlayQualityString: String { sourceSession.currentQuality?.title ?? String(localized: "清晰度") }
    var fullUIQualityTitle: String { sourceSession.currentPlayURLTitle }
    var currentPlayURL: URL? {
        #if DEBUG
        if let auditVideo { return auditVideo }
        #endif
        return sourceSession.currentPlayURL
    }
    var currentError: Error? { sourceSession.playbackError }
    var isLiveEnded: Bool { sourceSession.isLiveEnded }
    var errorLoginRequest: AuthenticationRecoveryRequest? {
        if let request = sourceSession.authenticationRecovery { return request }
        guard currentError?.isLoginSuggested == true,
              let platform = SandboxPluginCatalog.platform(for: currentRoom.liveType),
              !DirectStreamPlatformIdentity.isDirectStream(currentRoom.liveType),
              !PlaylistPlatformIdentity.isPlaylist(currentRoom.liveType) else { return nil }
        return AuthenticationRecoveryRequest(pluginIDs: [platform.pluginId])
    }
    var pendingLoginRequest: AuthenticationRecoveryRequest?

    private(set) var playerOption = PlayerOptions()
    private(set) var playerCoordinator = KSVideoPlayer.Coordinator()
    var showControlView = true
    var isPlaying = false
    private(set) var isOnDemand = false
    var userPaused = false

    @ObservationIgnored private let livePlayerCallbacks = LiveKSPlayerCallbacks()
    @ObservationIgnored private var mediaFence: PlaybackCallbackFence?
    @ObservationIgnored private var pendingPlayerFinish: (player: AnyObject, error: Error?, fence: PlaybackCallbackFence)?
    @ObservationIgnored private var resolvingWithMedia = false
    @ObservationIgnored private var reportRefreshFailure = false
    @ObservationIgnored private var statusCheckTask: Task<Void, Never>?
    @ObservationIgnored private var playbackDiagnosticsEnded = false
    @ObservationIgnored private var playbackDiagnosticsSuspended = false
    private(set) var playbackDiagnostics = PlaybackDiagnosticsSession()
    var startupStage: PlaybackStartupStage { playbackDiagnostics.startupStage }
    var recoveryNotice: PlaybackRecoveryNotice? { playbackDiagnostics.recoveryNotice }
    var hasObservedPlaybackProgress: Bool {
        currentPlayURL != nil && playbackDiagnostics.hasCurrentSourceProgress
    }

    private func makeSourceSession() -> RoomSourceSession {
        let configuration = RoomSourceSession.Configuration(
            clearsMediaImmediatelyOnSwitch: true,
            liveReconnectPolicy: .playerManaged,
            defaultPlaybackQuality: appViewModel.playerSettingsViewModel.defaultPlaybackQuality,
            onSourceAssigned: { [weak self] quality, url, policy in
                self?.assignSource(quality, url: url, policy: policy)
            },
            onSourceFailure: { [weak self] room, _ in
                self?.sourceFailed(room: room)
            }
        )
        #if DEBUG
        if isTVUIAuditFixture {
            return RoomSourceSession(room: currentRoom, configuration: configuration,
                                     recoveryCoordinator: recoveryCoordinator,
                                     platformForLiveType: { LiveParseJSPlatform(pluginId: $0.rawValue, liveTypes: [$0]) })
        }
        #endif
        return RoomSourceSession(room: currentRoom, configuration: configuration,
                                 recoveryCoordinator: recoveryCoordinator)
    }

    func interruptPlaybackDiagnostics() {
        playbackDiagnosticsSuspended = true
        playbackDiagnostics.interruptStartup()
    }

    func endPlaybackDiagnostics() {
        guard !playbackDiagnosticsEnded else { return }
        playbackDiagnosticsEnded = true
        sourceSession.teardown()
        detachPlayer()
        disConnectSocket()
        stopRoomTimers()
        playbackDiagnostics.end()
    }

    isolated deinit {
        statusCheckTask?.cancel()
        stopRoomTimers()
    }

    private func detachPlayer() {
        mediaFence = nil
        resolvingWithMedia = false
        reportRefreshFailure = false
        pendingPlayerFinish = nil
        pendingLoginRequest = nil
        statusCheckTask?.cancel()
        stopLiveStatusPolling()
        recoveryCoordinator.stop()
        livePlayerCallbacks.onPlaybackTime = nil
        livePlayerCallbacks.unbind()
        playerCoordinator.resetPlayer()
        isPlaying = false
        userPaused = false
        isOnDemand = false
    }

    // One recovery budget follows the source session. Diagnostics are scoped to
    // each room visit, so sampling and recovery notices use the current visit.
    @ObservationIgnored private lazy var recoveryCoordinator = PlaybackRecoveryCoordinator(
        config: .desktopTV(stallMonitoringEnabled: true),
        actions: RecoveryActions(
            refreshSameURL: { [weak self] in
                guard let self else { return }
                self.changePlayUrl(cdnIndex: self.currentCdnIndex, urlIndex: self.currentQualityIndex)
            },
            switchCDN: { [weak self] in
                guard let self else { return }
                if let next = self.nextCdnIndex() {
                    self.changePlayUrl(cdnIndex: next, urlIndex: 0)
                } else {
                    self.refreshForRecovery()
                }
            },
            reloadPlayArgs: { [weak self] in self?.refreshForRecovery() },
            reportFailed: { [weak self] reason in
                self?.checkLiveStatusOnError(error: NSError(
                    domain: "AngelLive.Player.Recovery", code: -1001,
                    userInfo: [NSLocalizedDescriptionKey: reason]
                ))
            }
        ),
        sample: { [weak self] in self?.samplePlayback() },
        observation: { [weak self] observation in
            guard let self, self.activeMediaFence != nil else { return }
            if case .sample = observation { return }
            self.playbackDiagnostics.observe(observation)
        }
    )

    private let danmakuSession = DanmakuSessionCoordinator()
    var danmuCoordinator = DanmuView.Coordinator()
    let danmuShootScheduler = DanmakuShootScheduler() // §6.2 去突发:把批量弹幕摊开逐条发射
    private let danmakuTranslationPipeline: DanmakuTranslationPipeline?
    private var isDanmakuTranslationSuspended = false
    
    var roomType: LiveRoomListType
    var historyList: [LiveModel]?
    
    //Toast
    var showToast: Bool = false
    private(set) var toastID = UUID()
    var toastTitle: String = ""
    var toastTypeIsSuccess: Bool = false
    var toastOptions = SimpleToastOptions(
        alignment: .topLeading, hideAfter: 1.5
    )
    
    var lastOptionState: PlayControlFocusableField?
    var showTop = false
    var onceTips = false
    var showDanmuSettingView = false
    var showControl = false
    var showTips = false {
        didSet {
            if showTips == true {
                startTipsTimer()
                onceTips = true
            }
        }
    }
    var controlViewOptionSecond = 5 {
        didSet {
            if controlViewOptionSecond == 5 {
                startTimer()
            }
        }
    }
    var tipOptionSecond = 3
    var contolTimer: Timer? = nil
    var tipsTimer: Timer? = nil
    private var liveFlagTimer: Timer? = nil
    private var liveStatusPollingSession: LiveStatusPollingSession?
    /// 弹幕状态气泡文案;非空即显示,几秒后自动清空
    var danmuStatusHint: String? = nil
    private(set) var fullUIDanmakuStatus: DanmakuConnectionStatus?
    private(set) var showsFullUIDanmakuHint = false
    private var fullUIDanmakuHintHideTask: Task<Void, Never>?
    /// 自动隐藏气泡的延迟任务
    private var danmuHintHideTask: Task<Void, Never>? = nil
    var supportsDanmu: Bool {
        isTVUIAuditFixture || PlatformCapability.supports(.danmaku, for: currentRoom.liveType)
    }

#if DEBUG
    @ObservationIgnored private(set) var isTVUIAuditFixture = false
#else
    var isTVUIAuditFixture: Bool { false }
#endif

#if DEBUG
    @ObservationIgnored private(set) var tvUIAuditSettings: TVUIAuditSettings?

    private var auditVideo: URL?

    init(tvUIAuditRoom room: LiveModel, appViewModel: AppState, playArgs: [LiveQualityModel], localVideo: URL? = nil) {
        currentRoom = room
        self.appViewModel = appViewModel
        roomType = .live
        danmakuTranslationPipeline = nil
        isTVUIAuditFixture = true
        playbackDiagnostics = PlaybackDiagnosticsSession(isLoggingEnabled: { false }, finishStartup: { _ in })
        if let localVideo {
            auditVideo = localVideo
            playerOption.registerRemoteControll = false
            playerOption.isLoopPlay = true
            playbackDiagnostics.sourceAssigned(pluginID: room.liveType.rawValue, lineID: "source-a", line: 0, quality: 0)
            recoveryCoordinator.playbackConfigured(isLive: false)
            bindCallbacks(for: sourceSession.callbackFence)
            return
        }
        tvUIAuditSettings = TVUIAuditSettings()
        userPaused = true
        isPlaying = true
        subtitlePlayback.startAutomatically(activationID: subtitlePlayback.activationID)
        sourceSession.applyResolvedPlayArgs(playArgs, preferredSelection: (0, 0))
    }
#endif

    init(currentRoom: LiveModel, appViewModel: AppState, enterFromLive: Bool, roomType: LiveRoomListType) {
        KSOptions.isAutoPlay = true
        KSOptions.isSecondOpen = true
        self.currentRoom = currentRoom
        self.appViewModel = appViewModel
        currentRoomIsLiked = appViewModel.favoriteViewModel.isFavorited(room: currentRoom)
        self.roomType = roomType
        danmakuTranslationPipeline = DanmakuTranslationPipeline()
        loadSource(for: currentRoom, action: .openedRoom) { sourceSession.beginInitialLoad() }
    }

    // MARK: - Source lifecycle

    func reloadRoom(liveModel: LiveModel) {
        guard !playbackDiagnosticsEnded, !isTVUIAuditFixture, liveModel != currentRoom else { return }
        detachPlayer()
        disConnectSocket()
        subtitlePlayback.stop()
        playbackDiagnostics.end()
        playbackDiagnostics = PlaybackDiagnosticsSession()
        currentRoomIsLiked = appViewModel.favoriteViewModel.isFavorited(room: liveModel)
        currentRoomLikeLoading = false
        showToast = false
        loadSource(for: liveModel, action: .openedRoom) { sourceSession.switchRoom(liveModel) }
        currentRoom = sourceSession.currentRoom
    }

    func retryCurrentPlayer() {
        guard !playbackDiagnosticsEnded, !isTVUIAuditFixture else { return }
        // Invalidate the failed engine even if resolution returns the same URL.
        detachPlayer()
        loadSource(for: currentRoom, action: .retriedPlayback) { sourceSession.beginManualRetry() }
    }

    func refreshPlayback(reportFailure: Bool) {
        guard !playbackDiagnosticsEnded, !isTVUIAuditFixture else { return }
        if currentError != nil || isLiveEnded {
            retryCurrentPlayer()
            return
        }
        loadSource(for: currentRoom, action: .retriedPlayback, reportFailure: reportFailure) {
            sourceSession.refreshCurrentRoom(preservingSelection: true)
        }
    }

    private func loadSource(
        for room: LiveModel, action: SupportDiagnosticAction, reportFailure: Bool = false,
        begin: () -> Task<Void, Never>?
    ) {
        statusCheckTask?.cancel()
        reportRefreshFailure = reportFailure
        playbackDiagnostics.fetchingSource()
        let operation = SupportDiagnosticsService.shared.recordAction(
            action, context: SupportDiagnosticActionContext.room(
                room, additional: ["silentRefresh": String(action == .retriedPlayback && mediaFence != nil)]
            )
        )
        let task = SupportDiagnosticContext.$operationID.withValue(operation, operation: begin)
        monitorRetainedMedia(during: task)
    }

    enum PlaybackQualitySelectionResult: Equatable {
        case accepted
        case loginRecovery
        case unchanged
    }

    func selectPlaybackQuality(cdnIndex: Int, urlIndex: Int) -> PlaybackQualitySelectionResult {
        guard !playbackDiagnosticsEnded else { return .unchanged }
        let previous = sourceSession.selectionGeneration
        let operation = selectionOperation(cdn: cdnIndex, quality: urlIndex, automatic: false)
        let task = SupportDiagnosticContext.$operationID.withValue(operation) {
            sourceSession.selectQuality(cdnIndex: cdnIndex, qualityIndex: urlIndex)
        }
        if sourceSession.selectionGeneration != previous {
            reportRefreshFailure = false
            monitorRetainedMedia(during: task)
            return .accepted
        }

        defer { sourceSession.clearQualityNotice() }
        if let request = sourceSession.authenticationRecovery {
            pendingLoginRequest = request
            #if DEBUG
            if isTVUIAuditFixture {
                pendingLoginRequest = AuthenticationRecoveryRequest(pluginIDs: TVUIAuditFixtures.loginPluginIDs)
            }
            #endif
            return .loginRecovery
        }
        if let notice = sourceSession.lockedQualityNotice { showToast(false, title: notice) }
        return .unchanged
    }

    private func selectionOperation(cdn: Int, quality: Int, automatic: Bool) -> UUID? {
        guard !isTVUIAuditFixture, let args = currentRoomPlayArgs,
              currentCdnIndex != cdn || currentQualityIndex != quality,
              let selection = RoomPlaybackResolver.selection(in: args, cdnIndex: cdn, qualityIndex: quality),
              !RoomPlaybackResolver.isLocked(selection.quality) else { return nil }
        return recordSelection(currentCdnIndex != cdn ? .selectedLine : .selectedQuality,
                               line: args[cdn], index: cdn, quality: selection.quality,
                               qualityIndex: quality, automatic: automatic)
    }

    private func recordSelection(
        _ action: SupportDiagnosticAction, line: LiveQualityModel, index: Int,
        quality: LiveQualityDetail, qualityIndex: Int, automatic: Bool
    ) -> UUID? {
        SupportDiagnosticsService.shared.recordAction(
            action, context: SupportDiagnosticActionContext.selection(
                room: currentRoom, lineIndex: index, lineName: line.displayName ?? line.cdn,
                qualityIndex: qualityIndex, qualityName: quality.title,
                playerKernel: playerOption.playerTypes.first.map { String(describing: $0) },
                additional: ["selection": automatic ? "automatic" : "user"]
            )
        )
    }

    private func assignSource(
        _ quality: LiveQualityDetail, url: URL, policy: RoomSourceSession.LiveReconnectPolicy
    ) {
        let fence = sourceSession.callbackFence
        guard sourceSession.accepts(fence), let line = currentRoomPlayArgs?[currentCdnIndex] else { return }
        let firstAssignment = mediaFence == nil
        statusCheckTask?.cancel()
        resolvingWithMedia = false
        pendingPlayerFinish = nil
        reportRefreshFailure = false
        let options = KSPlayerRetryClassifier.makeRetryOptions(
            quality: quality, fallbackUserAgent: "libmpv", liveReconnectPolicy: KSPlayerLiveReconnectPolicy(policy)
        ) { options in
            options.registerRemoteControll = false
            options.syncSystemRate = SettingStore().syncSystemRate
        }
        playerOption = options
        isOnDemand = !recoveryCoordinator.isLive
        if !isTVUIAuditFixture {
            if firstAssignment, SupportDiagnosticContext.operationID != nil {
                _ = recordSelection(.playbackConfigured, line: line, index: currentCdnIndex,
                                    quality: quality, qualityIndex: currentQualityIndex, automatic: true)
            }
            let native = DirectStreamPlatformIdentity.isDirectStream(currentRoom.liveType)
                || PlaylistPlatformIdentity.isPlaylist(currentRoom.liveType)
            BugsnagBootstrap.setLiveContext(platform: native ? nil : currentRoom.liveType.rawValue,
                                            roomID: native ? nil : currentRoom.roomId)
            BugsnagBootstrap.setPlayerKernel(options.playerTypes.map { String(describing: $0) }.joined(separator: ","))
        }
        playbackDiagnostics.sourceAssigned(
            pluginID: SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId ?? currentRoom.liveType.rawValue,
            lineID: line.cdn, line: currentCdnIndex, quality: currentQualityIndex
        )
        if playbackDiagnosticsSuspended { playbackDiagnostics.interruptStartup() }

        if !firstAssignment, let layer = playerCoordinator.playerLayer, layer.url == url {
            bindCallbacks(for: fence)
            livePlayerCallbacks.reopen(layer, url: url, options: options)
        } else {
            // A retired SwiftUI surface may dismantle after the next one mounts.
            // Give its resetPlayer() a separate coordinator and media sender.
            livePlayerCallbacks.unbind()
            playerCoordinator.resetPlayer()
            playerCoordinator = KSVideoPlayer.Coordinator()
            bindCallbacks(for: fence)
        }

        if firstAssignment, !isTVUIAuditFixture {
            startLiveStatusPollingIfNeeded()
            if appViewModel.danmuSettingsViewModel.showDanmu { getDanmuInfo() }
        }
        renewLiveStatusPolling()
    }

    private func sourceFailed(room: LiveModel) {
        guard room == currentRoom, !playbackDiagnosticsEnded else { return }
        playbackDiagnostics.sourceUnavailable()
        if reportRefreshFailure, currentPlayURL != nil {
            showToast(false, title: "刷新失败，请稍后重试")
        }
        reportRefreshFailure = false
        if currentPlayURL != nil, currentError == nil, !isLiveEnded { resumeRetainedMedia() }
    }

    // A refresh or quality preparation can outlive the stream it is replacing.
    // Keep its finish only until a replacement commits or the request fails.
    private func monitorRetainedMedia(during task: Task<Void, Never>?) {
        guard let task, currentPlayURL != nil else { return }
        statusCheckTask?.cancel()
        pendingPlayerFinish = nil
        resolvingWithMedia = true
        let fence = sourceSession.callbackFence
        bindCallbacks(for: fence)
        renewLiveStatusPolling()
        Task { @MainActor [weak self] in
            await task.value
            // A cancelled preparation can return without either source callback.
            guard let self, self.resolvingWithMedia, self.sourceSession.accepts(fence) else { return }
            self.resumeRetainedMedia()
        }
    }

    private func resumeRetainedMedia() {
        resolvingWithMedia = false
        reportRefreshFailure = false
        bindCallbacks(for: sourceSession.callbackFence)
        renewLiveStatusPolling()
        let finish = pendingPlayerFinish
        pendingPlayerFinish = nil
        if let finish, let layer = watchedPlayerLayer, finish.player === layer.player {
            handleFinish(layer, error: finish.error, fence: finish.fence)
        }
    }

    private func startLiveStatusPollingIfNeeded() {
        guard liveFlagTimer == nil, appViewModel.playerSettingsViewModel.openExitPlayerViewWhenLiveEnd,
              PlatformHostBehavior.supportsLiveEndPolling(for: currentRoom.liveType) else { return }
        let interval = TimeInterval(appViewModel.playerSettingsViewModel.openExitPlayerViewWhenLiveEndSecond)
        liveFlagTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.liveStatusPollingSession?.poll() }
        }
    }

    // MARK: - KSPlayer

    private func bindCallbacks(for fence: PlaybackCallbackFence) {
        guard sourceSession.accepts(fence) else { return }
        mediaFence = fence
        livePlayerCallbacks.diagnostics = playbackDiagnostics
        if let layer = playerCoordinator.playerLayer { livePlayerCallbacks.bind(to: layer) }
        livePlayerCallbacks.onPlaybackTime = { [weak self] layer, time, _ in
            guard let self, self.accepts(layer, fence: fence) else { return }
            self.playbackDiagnostics.observeMediaTime(time, on: layer)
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

    private func handleFinish(_ layer: KSPlayerLayer, error: Error?, fence: PlaybackCallbackFence) {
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

    func getDanmuInfo() {
        guard !playbackDiagnosticsEnded else { return }
        guard !isTVUIAuditFixture else { return }
        let room = currentRoom
        let result = danmakuSession.start(
            for: room, supported: supportsDanmu, delegate: self,
            isCurrent: { [weak self] in self?.playbackDiagnosticsEnded == false && self?.currentRoom == room },
            onCancelled: { [weak self] in
                self?.updateFullUIDanmakuStatus(nil)
            }
        ) { [weak self] _ in
            self?.updateFullUIDanmakuStatus(.failed)
        }
        if case .started = result { updateFullUIDanmakuStatus(.connecting) }
    }
    
    func disConnectSocket() {
        danmakuSession.disconnect()

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline?.reset()
        danmuCoordinator.invalidatePendingMessages()

        danmuHintHideTask?.cancel()
        danmuHintHideTask = nil
        danmuStatusHint = nil
        fullUIDanmakuHintHideTask?.cancel()
        fullUIDanmakuHintHideTask = nil
        fullUIDanmakuStatus = nil
        showsFullUIDanmakuHint = false
    }

    @MainActor
    func suspendDanmakuTranslationForBackground() {
        interruptPlaybackDiagnostics()
        isDanmakuTranslationSuspended = true
        danmakuTranslationPipeline?.reset()
    }

    @MainActor
    func resumeDanmakuTranslationAfterBackground() {
        guard !playbackDiagnosticsEnded else { return }
        playbackDiagnosticsSuspended = false
        isDanmakuTranslationSuspended = false
    }

    func showToast(_ success: Bool, title: String, hideAfter: TimeInterval? = 1.5) {
        toastID = UUID()
        self.showToast = true
        self.toastTitle = title
        self.toastTypeIsSuccess = success
        self.toastOptions = SimpleToastOptions(
            alignment: .topLeading, hideAfter: hideAfter
        )
    }
}

extension RoomInfoViewModel: WebSocketConnectionDelegate {
    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        guard let danmakuTranslationPipeline else { return }
        let settings = appViewModel.danmuSettingsViewModel
        guard settings.showDanmu else { return }
        danmakuTranslationPipeline.ingest(
            message, danmuSettings: settings, isTranslationSuspended: isDanmakuTranslationSuspended,
            onNativeTranslationFailure: { [weak self] _ in
                guard let self, self.supportsDanmu else { return }
                self.showDanmuHint("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
            }
        ) { [weak self] message in
            self?.deliverDanmakuMessage(message)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        let settings = appViewModel.danmuSettingsViewModel
        guard settings.showDanmu else { return }
        let showColorDanmu = settings.showColorDanmu
        let alpha = settings.danmuAlpha
        let font = CGFloat(settings.danmuFontSize)
        danmuShootScheduler.enqueue { [danmuCoordinator] in
            danmuCoordinator.shoot(message, showColorDanmu: showColorDanmu, alpha: alpha, font: font, usesFullUI: true)
        }
    }
    
    func webSocketDidConnect() {
        updateFullUIDanmakuStatus(.connected)
    }

    func webSocketDidDisconnect(error: Error?) {
        updateFullUIDanmakuStatus(.failed)
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        updateFullUIDanmakuStatus(.reconnecting)
    }

    @MainActor
    private func updateFullUIDanmakuStatus(_ status: DanmakuConnectionStatus?) {
        // Repeated callbacks for a single reconnect must share its four-second display window.
        guard status != fullUIDanmakuStatus else { return }
        fullUIDanmakuHintHideTask?.cancel()
        fullUIDanmakuHintHideTask = nil
        fullUIDanmakuStatus = status
        showsFullUIDanmakuHint = status != nil
        guard let duration = status?.visibleDuration else { return }
        fullUIDanmakuHintHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.showsFullUIDanmakuHint = false
            if status == .connected { self?.fullUIDanmakuStatus = nil }
            self?.fullUIDanmakuHintHideTask = nil
        }
    }

    /// 显示左下角气泡并安排自动隐藏(默认 3 秒)。重复调用会重置计时。
    @MainActor
    private func showDanmuHint(_ text: String, autoHideAfter seconds: Double = 3.0) {
        danmuHintHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.25)) {
            danmuStatusHint = text
        }
        danmuHintHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                danmuStatusHint = nil
            }
        }
    }
    
    /// Keep the room's timer cadence, but cancel any in-flight poll when playback changes.
    @MainActor
    private func renewLiveStatusPolling() {
        guard liveFlagTimer != nil else { return }
        liveStatusPollingSession?.stop()
        let fence = sourceSession.callbackFence
        let room = fence.room
        liveStatusPollingSession = LiveStatusPollingSession(check: {
            try await ApiManager.getCurrentRoomLiveState(
                roomId: room.roomId, userId: room.userId, liveType: room.liveType
            )
        }, onEnded: { [weak self] in
            guard let self, self.sourceSession.accepts(fence) else { return }
            self.stopLiveStatusPolling()
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.playerEndPlay, object: nil)
        }, onFailure: { _ in
            Logger.warning("检查直播状态失败", category: .network)
        })
    }

    @MainActor
    func stopLiveStatusPolling() {
        liveFlagTimer?.invalidate()
        liveFlagTimer = nil
        liveStatusPollingSession?.stop()
        liveStatusPollingSession = nil
    }

    private func stopRoomTimers() {
        contolTimer?.invalidate()
        contolTimer = nil
        tipsTimer?.invalidate()
        tipsTimer = nil
        stopLiveStatusPolling()
    }

    //控制层timer和顶部提示timer
    func startTimer() {
        guard !playbackDiagnosticsEnded else { return }
        contolTimer?.invalidate() // 停止之前的计时器
        contolTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            // 线程前提:scheduledTimer 挂在当前(主)RunLoop,回调必在主线程,判断错误会 trap。
            MainActor.assumeIsolated {
                if self.controlViewOptionSecond > 0 {
                    self.controlViewOptionSecond -= 1
                } else {
                    self.showControl = false
                    if self.onceTips == false {
                        self.showTips = true
                    }
                    self.contolTimer?.invalidate() // 计时器停止
                }
            }
        }
    }
    
    func startTipsTimer() {
        guard !playbackDiagnosticsEnded, !onceTips else { return }
        tipsTimer?.invalidate() // 停止之前的计时器
        tipOptionSecond = 3 // 重置计时器

        tipsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            // 线程前提:scheduledTimer 挂在当前(主)RunLoop,回调必在主线程,判断错误会 trap。
            MainActor.assumeIsolated {
                if self.tipOptionSecond > 0 {
                    self.tipOptionSecond -= 1
                } else {
                    self.showTips = false
                    self.tipsTimer?.invalidate() // 计时器停止
                }
            }
        }
    }
}

// MARK: - Playback recovery

extension RoomInfoViewModel: PlaybackRecoveryHost {
    private var activeMediaFence: PlaybackCallbackFence? {
        guard let mediaFence, sourceSession.accepts(mediaFence), !resolvingWithMedia,
              currentError == nil, !isLiveEnded else { return nil }
        return mediaFence
    }

    var watchedPlayerLayer: KSPlayerLayer? {
        guard let fence = activeMediaFence, let layer = playerCoordinator.playerLayer,
              accepts(layer, fence: fence) else { return nil }
        return layer
    }

    private func samplePlayback() -> PlaybackSample? {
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

    private func refreshForRecovery() {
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
