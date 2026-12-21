//
//  RoomInfoViewModel.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//

import Foundation
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

/// 播放器显示状态
enum PlayerDisplayState {
    case loading
    case playing
    case error
    case streamerOffline  // 主播已下播
}

extension LiveModel {
    fileprivate var directStreamBookmark: StreamBookmark? {
        guard DirectStreamPlatformIdentity.isDirectStream(liveType) else { return nil }
        return StreamBookmarkService.shared.bookmarks.first { $0.id == roomId }
    }

    /// 直链名称来自用户输入。诊断仅记录来源类型和操作，不附带房间或清晰度详情。
    func macPlaybackDiagnosticContext(
        additional: [String: String] = [:],
        details: (LiveModel, [String: String]) -> [String: String] = SupportDiagnosticActionContext.room
    ) -> [String: String] {
        if DirectStreamPlatformIdentity.isDirectStream(liveType) {
            return SupportDiagnosticActionContext.platform(DirectStreamPlatformIdentity.platform, additional: additional)
        }
        return details(self, additional)
    }
}

// MARK: - 播放器常量配置
private enum PlayerConstants {
    /// 默认 User-Agent
    static let defaultUserAgent = "libmpv"
}

@MainActor @Observable
final class RoomInfoViewModel {
    private let initialRoom: LiveModel
    let subtitlePlayback = LiveSubtitlePlaybackState()
    let playbackDiagnostics = PlaybackDiagnosticsSession()
    @ObservationIgnored private(set) lazy var recoveryCoordinator: PlaybackRecoveryCoordinator = PlaybackRecoveryFactory.make(
        host: self, config: .desktopTV(stallMonitoringEnabled: true),
        diagnostics: playbackDiagnostics, observesMediaCallbacks: true
    )
    @ObservationIgnored private lazy var sourceSession: RoomSourceSession = RoomSourceSession(
        room: initialRoom,
        configuration: .init(
            clearsMediaImmediatelyOnSwitch: false,
            liveReconnectPolicy: .playerManaged,
            onSourceAssigned: { [weak self] quality, url, policy in
                self?.assignSource(quality, url: url, policy: policy)
            },
            onSourceFailure: { [weak self] room, error in
                self?.sourceFailed(in: room, error: error)
            }
        ),
        recoveryCoordinator: recoveryCoordinator
    )

    // A bookmark title can change without replacing the media or its callback fence.
    var currentRoom: LiveModel {
        let room = sourceSession.currentRoom
        return room.directStreamBookmark.map(LiveModel.directStream(from:)) ?? room
    }
    var currentPlayURL: URL? { sourceSession.currentPlayURL }
    var currentRoomPlayArgs: [LiveQualityModel]? { sourceSession.playArgs }
    var currentPlayQualityString: String { sourceSession.currentPlayURLTitle }
    var currentCdnIndex: Int { sourceSession.currentCDNIndex }
    var currentQualityIndex: Int { sourceSession.currentQualityIndex }
    var isLoading: Bool { sourceSession.isLoading }
    var startupStage: PlaybackStartupStage { playbackDiagnostics.startupStage }
    var recoveryNotice: PlaybackRecoveryNotice? { playbackDiagnostics.recoveryNotice }
    var hasObservedPlaybackProgress: Bool {
        currentPlayURL != nil && playbackDiagnostics.hasCurrentSourceProgress
    }

    var playError: Error? { sourceSession.playbackError ?? terminalEngineError }
    var playErrorMessage: String? {
        guard let playError else { return nil }
        return currentPlayURL == nil ? String(localized: "获取播放地址失败") : playError.localizedDescription
    }
    var displayState: PlayerDisplayState {
        if sourceSession.isLiveEnded || terminalEngineError?.isNotLive == true { return .streamerOffline }
        if playError != nil { return .error }
        return currentPlayURL == nil ? .loading : .playing
    }
    var authenticationRecovery: AuthenticationRecoveryRequest? {
        sourceSession.authenticationRecovery ?? terminalLoginRequest
    }
    var pendingLoginRequest: AuthenticationRecoveryRequest? {
        displayState == .playing ? sourceSession.authenticationRecovery : nil
    }
    var lockedQualityNotice: String? { sourceSession.lockedQualityNotice }

    func clearQualityNotice() {
        sourceSession.clearQualityNotice()
    }

    private(set) var playerOption: PlayerOptions?
    private(set) var assignedFence: PlaybackCallbackFence?
    private(set) var isPlaying = false
    private(set) var videoNaturalSize: CGSize?
    private(set) var isHLSStream = false
    private(set) var isOnDemand = false
    @ObservationIgnored private weak var playerCoordinator: KSVideoPlayer.Coordinator?
    @ObservationIgnored private let livePlayerCallbacks = LiveKSPlayerCallbacks()
    @ObservationIgnored private var statusCheckTask: Task<Void, Never>?
    @ObservationIgnored private var retainedFinish: (fence: PlaybackCallbackFence, player: ObjectIdentifier, error: Error?)?
    @ObservationIgnored private var switchFailure: Error?
    @ObservationIgnored private var directStreamAddress: String?
    @ObservationIgnored private var roomWithMedia: LiveModel?
    @ObservationIgnored private var playbackDiagnosticsEnded = false
    @ObservationIgnored private var playbackDiagnosticsSuspended = false
    private var terminalEngineError: Error?
    private var terminalLoginRequest: AuthenticationRecoveryRequest?

    init(room: LiveModel) {
        initialRoom = room
    }

    private struct DLNASource {
        let resource: DLNAMediaResource
        let streamFormat: LivePlaybackStreamFormat
    }

    private var dlnaSource: DLNASource?

    var dlnaCastResource: DLNAMediaResource? {
        guard let source = dlnaSource, currentPlayURL == source.resource.url else { return nil }
        return source.resource
    }

    // Compatibility also depends on time. Recheck expiring URLs at menu/picker entry.
    func revalidateDLNACastResource() {
        guard let source = dlnaSource else { return }
        if CastCompatibilityEvaluator.evaluate(
            url: source.resource.url, streamFormat: source.streamFormat, allowsHeaderDependentSource: true
        ) == .expiredURL {
            dlnaSource = nil
        }
    }

    private func makeDLNASource(url: URL, quality: LiveQualityDetail) -> DLNASource? {
        #if APPSTORE
        // The sandboxed target lacks incoming network permission for SSDP responses.
        return nil
        #else
        guard quality.decryption == nil,
              quality.playbackHints?.mediaTransform == nil,
              quality.playbackHints?.requiresCustomSegmentLoader != true else { return nil }
        let plan = RoomPlaybackResolver.resolvePlan(selectedQuality: quality)
        guard plan.audioURL == nil else { return nil }
        guard let resource = try? CastCompatibilityEvaluator.resource(
            url: url,
            title: currentRoom.roomTitle,
            streamFormat: plan.streamFormat,
            isLive: plan.isLive,
            headers: quality.headers,
            userAgent: quality.userAgent,
            allowsHeaderDependentSource: true
        ).get() else { return nil }
        return DLNASource(resource: resource, streamFormat: plan.streamFormat)
        #endif
    }

    private(set) var danmakuConnectionStatus: DanmakuConnectionStatus?
    private(set) var danmakuConnectionIssue: String?
    @ObservationIgnored private var danmakuStatusTask: Task<Void, Never>?

    // 弹幕相关属性
    private let danmakuSession = DanmakuSessionCoordinator()
    var danmuCoordinator = DanmuView.Coordinator() // 屏幕弹幕协调器
    let danmuShootScheduler = DanmakuShootScheduler() // §6.2 去突发:把批量弹幕摊开逐条发射
    private let danmakuTranslationPipeline = DanmakuTranslationPipeline()
    private var isDanmakuTranslationSuspended = false
    var danmuSettings = DanmuSettingModel() // 弹幕设置模型
    var supportsDanmu: Bool {
        PlatformCapability.supports(.danmaku, for: currentRoom.liveType)
    }

    // MARK: - 房间与播放源

    func loadPlayURL() async {
        guard !Task.isCancelled, !playbackDiagnosticsEnded, currentPlayURL == nil, !isLoading else { return }
        let operation = SupportDiagnosticsService.shared.recordAction(.openedRoom, context: currentRoom.macPlaybackDiagnosticContext())
        let task = SupportDiagnosticContext.$operationID.withValue(operation) { sourceSession.beginInitialLoad() }
        guard let task else { return }
        playbackDiagnostics.fetchingSource()
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func switchRoom(to room: LiveModel) async throws {
        guard !Task.isCancelled, !playbackDiagnosticsEnded else { throw CancellationError() }
        if room == sourceSession.currentRoom {
            let before = sourceSession.callbackFence
            sourceSession.switchRoom(room)
            if sourceSession.callbackFence != before { restoreRetainedSource() }
            return
        }

        switchFailure = nil
        let operation = SupportDiagnosticsService.shared.recordAction(
            .openedRoom, context: room.macPlaybackDiagnosticContext(additional: ["switchRoom": "true"])
        )
        let task = SupportDiagnosticContext.$operationID.withValue(operation) { sourceSession.switchRoom(room) }
        guard let task else { throw CancellationError() }
        let staging = sourceSession.callbackFence
        let generation = sourceSession.requestGeneration
        observeRetainedFinish(for: staging)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: { [weak self] in
            task.cancel()
            Task { @MainActor in
                guard let self, self.sourceSession.accepts(staging) else { return }
                // Cancelling the task prevents commit. Keep a retained engine's staging
                // fence valid for a finish received while its replacement was resolving.
                if self.currentPlayURL == nil { self.sourceSession.cancelActiveRequests() }
                self.restoreRetainedSource()
            }
        }
        try Task.checkCancellation()
        guard generation == sourceSession.requestGeneration else { throw CancellationError() }
        if sourceSession.currentRoom == room { return }
        guard sourceSession.accepts(staging) else { throw CancellationError() }
        let failure = switchFailure
        restoreRetainedSource()
        throw failure ?? CancellationError()
    }

    func refreshPlayback() {
        guard !playbackDiagnosticsEnded else { return }
        if displayState == .error || displayState == .streamerOffline {
            beginManualRetry()
            return
        }
        if isPlaybackRecovering {
            guard let assignedFence, accepts(assignedFence) else { return }
        }
        let operation = SupportDiagnosticsService.shared.recordAction(
            .retriedPlayback, context: currentRoom.macPlaybackDiagnosticContext(
                additional: ["silentRefresh": String(currentPlayURL != nil)]
            )
        )
        if currentPlayURL == nil { playbackDiagnostics.fetchingSource() }
        let task = SupportDiagnosticContext.$operationID.withValue(operation) {
            sourceSession.refreshCurrentRoom(preservingSelection: true)
        }
        observeCancellation(of: task)
    }

    func beginManualRetry() {
        guard !playbackDiagnosticsEnded else { return }
        detachEngineCallbacks()
        playerCoordinator?.resetPlayer()
        subtitlePlayback.stop()
        dlnaSource = nil
        isOnDemand = false
        isHLSStream = false
        videoNaturalSize = nil
        terminalEngineError = nil
        terminalLoginRequest = nil
        playbackDiagnostics.fetchingSource()
        let operation = SupportDiagnosticsService.shared.recordAction(
            .retriedPlayback, context: currentRoom.macPlaybackDiagnosticContext(additional: ["silentRefresh": "false"])
        )
        _ = SupportDiagnosticContext.$operationID.withValue(operation) {
            sourceSession.beginManualRetry()
        }
        recoveryCoordinator.start()
    }

    enum PlaybackSelectionOrigin: String {
        case automatic
        case user
    }

    func changePlayUrl(cdnIndex: Int, urlIndex: Int) {
        guard let assignedFence, accepts(assignedFence) else { return }
        changePlayUrl(cdnIndex: cdnIndex, urlIndex: urlIndex, selectionOrigin: .automatic)
    }

    func changePlayUrl(cdnIndex: Int, urlIndex: Int, selectionOrigin: PlaybackSelectionOrigin) {
        guard !playbackDiagnosticsEnded, let args = currentRoomPlayArgs else { return }
        let operation: UUID?
        if let selection = RoomPlaybackResolver.selection(in: args, cdnIndex: cdnIndex, qualityIndex: urlIndex),
           !RoomPlaybackResolver.isLocked(selection.quality),
           currentCdnIndex != cdnIndex || currentQualityIndex != urlIndex {
            operation = SupportDiagnosticsService.shared.recordAction(
                currentCdnIndex != cdnIndex ? .selectedLine : .selectedQuality,
                context: selectionDiagnosticContext(cdn: args[cdnIndex], quality: selection.quality,
                                                    cdnIndex: cdnIndex, qualityIndex: urlIndex, origin: selectionOrigin)
            )
        } else {
            operation = nil
        }
        let task = SupportDiagnosticContext.$operationID.withValue(operation) {
            switch selectionOrigin {
            case .user:
                sourceSession.selectQuality(cdnIndex: cdnIndex, qualityIndex: urlIndex)
            case .automatic:
                sourceSession.applyResolvedPlayArgs(args, preferredSelection: (cdnIndex, urlIndex))
            }
        }
        observeCancellation(of: task)
    }

    // Cancellation from a resolver is intentionally silent in Core. Restore the retained
    // engine only if no later assignment or request took ownership while we waited.
    private func observeCancellation(of task: Task<Void, Never>?) {
        guard let task, currentPlayURL != nil else { return }
        let fence = sourceSession.callbackFence
        observeRetainedFinish(for: fence)
        Task { @MainActor [weak self] in
            await task.value
            guard let self, self.sourceSession.accepts(fence), self.assignedFence != fence,
                  self.displayState == .playing else { return }
            self.restoreRetainedSource()
        }
    }

    private func observeRetainedFinish(for fence: PlaybackCallbackFence) {
        statusCheckTask?.cancel()
        retainedFinish = nil
        guard let layer = playerCoordinator?.playerLayer, layer.url == currentPlayURL else { return }
        let player = ObjectIdentifier(layer.player)
        playerCoordinator?.onFinish = { [weak self, weak layer] sender, error in
            guard let self, self.sourceSession.accepts(fence), sender === layer,
                  self.playerCoordinator?.playerLayer === sender, ObjectIdentifier(sender.player) == player,
                  self.livePlayerCallbacks.isBound(to: sender),
                  KSPlayerRetryClassifier.classify(error) != .cancelled,
                  self.retainedFinish?.error == nil || error != nil else { return }
            self.retainedFinish = (fence, player, error)
        }
    }

    private func sourceFailed(in room: LiveModel, error: Error) {
        if room != sourceSession.currentRoom {
            switchFailure = error
            if displayState == .playing { restoreRetainedSource() }
            return
        }
        playbackDiagnostics.sourceUnavailable()
        if displayState == .playing {
            restoreRetainedSource(failure: error)
        } else {
            detachEngineCallbacks()
        }
    }

    private func restoreRetainedSource(failure: Error? = nil) {
        if displayState == .loading, !isLoading {
            // A switch can interrupt the first load before any media has been assigned.
            refreshPlayback()
            return
        }
        guard displayState == .playing else { return }
        let fence = sourceSession.callbackFence
        guard assignedFence != fence else { return }
        let finish = retainedFinish
        bindSource(fence)
        guard let layer = watchedPlayerLayer else { return }
        handleState(layer.state, layer: layer)
        if let finish, finish.fence == fence, finish.player == ObjectIdentifier(layer.player) {
            handleFinish(finish.error, fence: finish.fence)
        } else if let failure, isPlaybackRecovering, layer.state == .error || layer.state == .playedToTheEnd {
            // A failed source renewal cannot leave an ended, unsampled engine waiting for a tick.
            handleFinish(failure, fence: fence)
        }
    }

    // MARK: - 引擎与诊断

    private func assignSource(_ quality: LiveQualityDetail, url: URL, policy: RoomSourceSession.LiveReconnectPolicy) {
        let fence = sourceSession.callbackFence
        let room = fence.room
        let enteringRoom = roomWithMedia != room
        if enteringRoom, roomWithMedia != nil {
            disconnectSocket()
            danmuCoordinator.resetForRoomSwitch(showDanmu: danmuSettings.showDanmu)
            subtitlePlayback.stop()
        }
        roomWithMedia = room
        directStreamAddress = room.directStreamBookmark?.url
        if terminalEngineError != nil {
            terminalEngineError = nil
            terminalLoginRequest = nil
            recoveryCoordinator.start()
        }

        let plan = RoomPlaybackResolver.resolvePlan(selectedQuality: quality)
        let options = KSPlayerRetryClassifier.makeRetryOptions(
            quality: quality,
            fallbackUserAgent: PlayerConstants.defaultUserAgent,
            liveReconnectPolicy: KSPlayerLiveReconnectPolicy(policy)
        ) { option in
            option.isAutoPlay = true
            option.isSecondOpen = false
            option.enablesMacOSHighFrameRateClockTolerance = true
            option.registerRemoteControll = false
            option.automaticWindowResize = false
            // Rotate during decoding so AppKit relayout does not transform the root layer.
            option.isRotateByFilter = true
        }
        playerOption = options
        isPlaying = false
        isHLSStream = plan.isHLS
        isOnDemand = !plan.isLive
        videoNaturalSize = nil
        dlnaSource = makeDLNASource(url: url, quality: quality)
        recordAssignedSource(quality, enteringRoom: enteringRoom)
        bindSource(fence)
        if let layer = playerCoordinator?.playerLayer, layer.url == url {
            livePlayerCallbacks.reopen(layer, url: url, options: options)
        }
        if enteringRoom { getDanmuInfo() }
    }

    private func recordAssignedSource(_ quality: LiveQualityDetail, enteringRoom: Bool) {
        guard let args = currentRoomPlayArgs, args.indices.contains(currentCdnIndex) else { return }
        let room = currentRoom
        let cdn = args[currentCdnIndex]
        playbackDiagnostics.sourceAssigned(
            pluginID: SandboxPluginCatalog.platform(for: room.liveType)?.pluginId ?? room.liveType.rawValue,
            lineID: cdn.cdn, line: currentCdnIndex, quality: currentQualityIndex
        )
        if playbackDiagnosticsSuspended { playbackDiagnostics.interruptStartup() }
        if enteringRoom, SupportDiagnosticContext.operationID != nil {
            SupportDiagnosticsService.shared.recordAction(
                .playbackConfigured,
                context: selectionDiagnosticContext(cdn: cdn, quality: quality, cdnIndex: currentCdnIndex,
                                                    qualityIndex: currentQualityIndex, origin: .automatic)
            )
        }
        BugsnagBootstrap.setLiveContext(platform: room.liveType.rawValue, roomID: room.isHostProvided ? nil : room.roomId)
        BugsnagBootstrap.setPlayerKernel(diagnosticPlayerKernel)
    }

    private func selectionDiagnosticContext(
        cdn: LiveQualityModel, quality: LiveQualityDetail,
        cdnIndex: Int, qualityIndex: Int, origin: PlaybackSelectionOrigin
    ) -> [String: String] {
        currentRoom.macPlaybackDiagnosticContext(additional: ["selection": origin.rawValue]) { room, additional in
            SupportDiagnosticActionContext.selection(
                room: room,
                lineIndex: cdnIndex,
                lineName: cdn.displayName ?? cdn.cdn,
                qualityIndex: qualityIndex,
                qualityName: quality.title,
                playerKernel: diagnosticPlayerKernel,
                additional: additional
            )
        }
    }

    private var diagnosticPlayerKernel: String? {
        playerOption?.playerTypes.first.map { String(describing: $0) }
    }

    func accepts(_ fence: PlaybackCallbackFence) -> Bool {
        assignedFence == fence && sourceSession.accepts(fence) && displayState == .playing
    }

    var watchedPlayerLayer: KSPlayerLayer? {
        guard let assignedFence, accepts(assignedFence), let layer = playerCoordinator?.playerLayer,
              layer.url == currentPlayURL, livePlayerCallbacks.isBound(to: layer) else { return nil }
        return layer
    }

    private func bindSource(_ fence: PlaybackCallbackFence) {
        statusCheckTask?.cancel()
        statusCheckTask = nil
        retainedFinish = nil
        assignedFence = fence
        if let playerCoordinator { setPlayerDelegate(playerCoordinator: playerCoordinator) }
        guard DirectStreamPlatformIdentity.isDirectStream(fence.room.liveType) else { return }
        // Both real-time callbacks and the recovery sampler can confirm the first advancing clock.
        let markStarted: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.accepts(fence), self.playbackDiagnostics.hasCurrentSourceProgress else { return }
                await self.sourceSession.markPlaybackStartedIfNeeded()
            }
        }
        if playbackDiagnostics.hasCurrentSourceProgress {
            markStarted()
        } else {
            withObservationTracking {
                _ = playbackDiagnostics.hasCurrentSourceProgress
            } onChange: {
                markStarted()
            }
        }
    }

    func setPlayerDelegate(playerCoordinator: KSVideoPlayer.Coordinator) {
        guard !playbackDiagnosticsEnded else { return }
        self.playerCoordinator = playerCoordinator
        guard let fence = assignedFence, accepts(fence) else { return }
        if let layer = playerCoordinator.playerLayer, layer.url == currentPlayURL {
            livePlayerCallbacks.bind(to: layer)
        }
        livePlayerCallbacks.diagnostics = playbackDiagnostics
        livePlayerCallbacks.onPlaybackTime = { [weak self] layer, time, _ in
            guard let self, self.accepts(fence), self.watchedPlayerLayer === layer else { return }
            self.updateVideoSize(from: layer)
            self.playbackDiagnostics.observeMediaTime(time, on: layer)
        }
        // KSPlayer's coordinator remains the layer delegate, including during PiP.
        playerCoordinator.onStateChanged = { [weak self] layer, state in
            guard let self, self.accepts(fence), self.playerCoordinator?.playerLayer === layer,
                  layer.url == self.currentPlayURL else { return }
            self.livePlayerCallbacks.bind(to: layer)
            self.handleState(state, layer: layer)
        }
        playerCoordinator.onFinish = { [weak self] layer, error in
            guard let self, self.accepts(fence), self.watchedPlayerLayer === layer else { return }
            self.handleFinish(error, fence: fence)
        }
    }

    private func detachEngineCallbacks() {
        assignedFence = nil
        playerOption = nil
        retainedFinish = nil
        isPlaying = false
        statusCheckTask?.cancel()
        statusCheckTask = nil
        playerCoordinator?.onStateChanged = nil
        playerCoordinator?.onFinish = nil
        livePlayerCallbacks.unbind()
        livePlayerCallbacks.onPlaybackTime = nil
        livePlayerCallbacks.diagnostics = nil
    }

    func interruptPlaybackDiagnostics() {
        playbackDiagnosticsSuspended = true
        playbackDiagnostics.interruptStartup()
    }

    func endPlaybackDiagnostics() {
        guard !playbackDiagnosticsEnded else { return }
        playbackDiagnosticsEnded = true
        detachEngineCallbacks()
        sourceSession.teardown()
        subtitlePlayback.stop()
        disconnectSocket()
        dlnaSource = nil
        playbackDiagnostics.end()
    }

    /// 手动应用当前弹幕设置到正在展示的弹幕层（避免等待下一轮消息）
    @MainActor
    func applyDanmuSettings() {
        guard !playbackDiagnosticsEnded else { return }
        danmuCoordinator.applyConfiguration(
            speed: CGFloat(danmuSettings.danmuSpeed),
            font: CGFloat(danmuSettings.danmuFontSize),
            paddingTop: CGFloat(danmuSettings.danmuTopMargin),
            paddingBottom: CGFloat(danmuSettings.danmuBottomMargin)
        )
    }

    // MARK: - 弹幕相关方法

    /// 检查平台是否支持弹幕
    func platformSupportsDanmu() -> Bool {
        supportsDanmu
    }

    /// 获取弹幕连接信息并连接
    func getDanmuInfo() {
        guard !playbackDiagnosticsEnded else { return }
        let room = currentRoom
        danmakuSession.start(
            for: room, supported: platformSupportsDanmu(), delegate: self,
            isCurrent: { [weak self] in self?.playbackDiagnosticsEnded == false && self?.currentRoom == room },
            onResolving: { [weak self] in self?.updateDanmakuStatus(.connecting) },
            onCancelled: { [weak self] in self?.updateDanmakuStatus(nil) }
        ) { [weak self] error in
            guard let self else { return }
            Logger.error(error, message: "获取弹幕连接失败", category: .danmu)
            updateDanmakuStatus(.failed, issue: String(localized: "无法建立弹幕连接。"))
        }
    }

    /// 断开弹幕连接
    @MainActor
    func disconnectSocket() {
        updateDanmakuStatus(nil)
        danmakuSession.disconnect()

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline.reset()
    }

    private func updateDanmakuStatus(_ status: DanmakuConnectionStatus?, issue: String? = nil) {
        danmakuStatusTask?.cancel()
        danmakuStatusTask = nil
        danmakuConnectionStatus = status
        danmakuConnectionIssue = nil
        guard let duration = status?.visibleDuration else { return }
        danmakuStatusTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.danmakuConnectionIssue = issue
            self.danmakuConnectionStatus = nil
            self.danmakuStatusTask = nil
        }
    }

    @MainActor
    func suspendDanmakuTranslationForBackground() {
        interruptPlaybackDiagnostics()
        isDanmakuTranslationSuspended = true
        danmakuTranslationPipeline.reset()
    }

    @MainActor
    func resumeDanmakuTranslationAfterBackground() {
        guard !playbackDiagnosticsEnded else { return }
        playbackDiagnosticsSuspended = false
        isDanmakuTranslationSuspended = false
    }

    func reactivateDirectStreamIfNeeded() {
        guard let bookmark = currentRoom.directStreamBookmark, directStreamAddress != bookmark.url else { return }
        refreshPlayback()
    }

    /// 切换弹幕显示状态
    @MainActor
    func toggleDanmuDisplay() {
        guard supportsDanmu else { return }
        setDanmuDisplay(!danmuSettings.showDanmu)
    }

    /// 只切换弹幕显示，保留现有连接。
    @MainActor
    func setDanmuDisplay(_ enabled: Bool) {
        guard enabled != danmuSettings.showDanmu else { return }
        danmuSettings.showDanmu = enabled
        if enabled {
            danmuCoordinator.play()
        } else {
            danmuCoordinator.clear()
        }
    }
}

// MARK: - WebSocketConnectionDelegate
extension RoomInfoViewModel: WebSocketConnectionDelegate {
    func webSocketDidConnect() {
        updateDanmakuStatus(.connected)
        Logger.info("弹幕服务已连接", category: .danmu)
    }

    func webSocketDidDisconnect(error: Error?) {
        if let error {
            updateDanmakuStatus(.failed, issue: String(localized: "弹幕连接已断开。"))
            Logger.error(error, message: "弹幕服务断开", category: .danmu)
        } else {
            updateDanmakuStatus(nil)
        }
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        guard attempt == 1 else { return }
        updateDanmakuStatus(.reconnecting, issue: String(localized: "弹幕正在尝试重新连接。"))
    }

    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        // 屏蔽词作用于 text:图片弹幕的 text 是降级文案,语义与纯文本弹幕一致
        let originalText = message.text
        let blockVersion = danmuSettings.blockedKeywordsVersion
        guard !danmuSettings.shouldBlockDanmu(originalText) else { return }
        if isDanmakuTranslationSuspended {
            deliverDanmakuMessage(message)
            return
        }
        danmakuTranslationPipeline.enqueue(message) { [weak self] translatedMessage in
            guard let self else { return }
            if blockVersion != self.danmuSettings.blockedKeywordsVersion {
                guard !self.danmuSettings.shouldBlockDanmu(originalText) else { return }
            }
            self.deliverDanmakuMessage(translatedMessage)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        // 发射到屏幕弹幕（飞过效果）— §6.2 经去突发调度器摊开发射
        if danmuSettings.showDanmu {
            let showColorDanmu = danmuSettings.showColorDanmu
            let alpha = danmuSettings.danmuAlpha
            let font = CGFloat(danmuSettings.danmuFontSize)
            danmuShootScheduler.enqueue { [danmuCoordinator] in
                danmuCoordinator.shoot(message, showColorDanmu: showColorDanmu, alpha: alpha, font: font)
            }
        }
    }
}

// MARK: - KSPlayer callbacks and recovery

extension RoomInfoViewModel: PlaybackRecoveryHost {
    private var isPlaybackRecovering: Bool {
        if case .recovering = recoveryCoordinator.phase { return true }
        return false
    }

    private func updateVideoSize(from layer: KSPlayerLayer) {
        let size = layer.player.naturalSize
        if videoNaturalSize != size { videoNaturalSize = size }
    }

    private func handleState(_ state: KSPlayerState, layer: KSPlayerLayer) {
        updateVideoSize(from: layer)
        isPlaying = layer.player.isPlaying
        let mapped = mapKSPlayerEngineState(state)
        playbackDiagnostics.engineStateChanged(mapped, isPlaying: isPlaying)
        playbackDiagnostics.observeMediaState(state, on: layer)
        // The paired finish callback classifies EOF before the coordinator decides whether to retry.
        if state != .playedToTheEnd { recoveryCoordinator.stateChanged(mapped) }
    }

    private func handleFinish(_ error: Error?, fence: PlaybackCallbackFence) {
        guard accepts(fence) else { return }
        switch KSPlayerRetryClassifier.classify(error) {
        case .cancelled:
            return
        case .streamEnded:
            if let error, error.isNotLive {
                reportTerminalFailure(error, fence: fence)
            } else {
                // Normal completion for on-demand media, unexpected EOF for live media.
                recoveryCoordinator.finished(error: recoveryCoordinator.isLive ? error : nil)
            }
        case .transientNetworkIO:
            recoveryCoordinator.finished(error: error)
        case .authenticationRequired:
            guard let error else { return }
            if !error.isAuthRequired, !fence.room.isHostProvided,
               let platform = SandboxPluginCatalog.platform(for: fence.room.liveType) {
                reportTerminalFailure(PluginAuthenticationRequiredError(pluginIDs: [platform.pluginId]), fence: fence)
            } else {
                reportTerminalFailure(error, fence: fence)
            }
        case .fatalDecode, .unknown:
            if let error { checkLiveStatusOnError(error: error, fence: fence) }
        }
    }

    func checkLiveStatusOnError(error: Error) {
        guard let assignedFence, accepts(assignedFence) else { return }
        checkLiveStatusOnError(error: error, fence: assignedFence)
    }

    private func checkLiveStatusOnError(error: Error, fence: PlaybackCallbackFence) {
        guard !fence.room.isHostProvided, !isOnDemand else {
            reportTerminalFailure(error, fence: fence)
            return
        }
        statusCheckTask?.cancel()
        statusCheckTask = Task { @MainActor [weak self] in
            let room = fence.room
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
            guard let self, self.accepts(fence) else { return }
            let failure: Error = offline
                ? LiveParsePluginError.standardized(.init(code: .notLive, message: String(localized: "主播已下播")))
                : error
            self.reportTerminalFailure(failure, fence: fence)
        }
    }

    private func reportTerminalFailure(_ error: Error, fence: PlaybackCallbackFence) {
        guard accepts(fence) else { return }
        sourceSession.reportPlaybackFailure(error, for: fence)
        // Core suppresses presentation during automatic recovery. A terminal engine
        // failure cannot wait for another sample on a player that has stopped ticking.
        if isPlaybackRecovering {
            recoveryCoordinator.stop()
            terminalEngineError = error
            if error.isAuthRequired, !fence.room.isHostProvided,
               let platform = SandboxPluginCatalog.platform(for: fence.room.liveType) {
                terminalLoginRequest = AuthenticationRecoveryRequest(
                    pluginIDs: error.authRequiredPluginIDs.isEmpty ? [platform.pluginId] : error.authRequiredPluginIDs
                )
            }
        }
        detachEngineCallbacks()
    }

    func nextCdnIndex() -> Int? {
        guard let assignedFence, accepts(assignedFence),
              let args = currentRoomPlayArgs, args.count > 1 else { return nil }
        return (currentCdnIndex + 1) % args.count
    }
}
