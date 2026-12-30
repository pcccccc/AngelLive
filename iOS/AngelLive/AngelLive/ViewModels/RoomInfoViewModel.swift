//
//  RoomInfoViewModel.swift
//  AngelLive
//
//  Created by pangchong on 10/21/25.
//

import Foundation
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

extension LiveModel {
    /// A bookmark title is private input. Keep only the platform in playback diagnostics.
    var playbackDiagnosticRoom: LiveModel {
        guard isDirectStreamRoom else { return self }
        return LiveModel(userName: "", roomTitle: "", roomCover: "", userHeadImg: "",
                         liveType: liveType, liveState: nil, userId: "", roomId: "", liveWatchedCount: nil)
    }
}

/// 播放器显示状态
enum PlayerDisplayState {
    case loading
    case playing
    case error
    case streamerOffline  // 主播已下播
}

// MARK: - 播放器常量配置
private enum PlayerConstants {
    /// 弹幕消息最大数量限制
    static let maxDanmuMessageCount = 100
    /// 默认 User-Agent
    static let defaultUserAgent = "libmpv"
}

/// A published window can replace every visible row while the reader is scrolling.
/// Keep the position independently of the capped row count and of message timestamps.
struct LiveChatHistory {
    private(set) var generation = UUID()
    private(set) var endIndex = 0
    private(set) var rows: [ChatMessage] = []

    mutating func removeAll(keepingCapacity: Bool = false) {
        generation = UUID()
        endIndex = 0
        rows.removeAll(keepingCapacity: keepingCapacity)
    }

    fileprivate mutating func append(_ batch: [ChatMessage]) {
        let capacity = PlayerConstants.maxDanmuMessageCount
        endIndex += batch.count
        let incoming = batch.suffix(capacity)
        rows.removeFirst(max(0, rows.count + incoming.count - capacity))
        rows.append(contentsOf: incoming)
    }
}

@MainActor @Observable
final class RoomInfoViewModel {
    let subtitlePlayback = LiveSubtitlePlaybackState()
    private let entryRoom: LiveModel
    @ObservationIgnored private lazy var sourceSession = RoomSourceSession(
        room: entryRoom,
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

    var currentRoom: LiveModel { sourceSession.currentRoom }
    var currentPlayURL: URL? { sourceSession.currentPlayURL }
    var currentRoomPlayArgs: [LiveQualityModel]? { sourceSession.playArgs }
    var currentPlayQualityString: String { sourceSession.currentPlayURLTitle }
    var currentCdnIndex: Int { sourceSession.currentCDNIndex }
    var currentQualityIndex: Int { sourceSession.currentQualityIndex }
    var currentVideoFraming: LivePlaybackVideoFraming? { sourceSession.currentQuality?.playbackHints?.videoFraming }
    var isLoading: Bool { sourceSession.isLoading }
    var playError: Error? { sourceSession.playbackError }
    var playErrorMessage: String? { playError?.liveParseMessage }
    var displayState: PlayerDisplayState {
        if sourceSession.isLiveEnded { return .streamerOffline }
        if playError != nil { return .error }
        return currentPlayURL == nil ? .loading : .playing
    }

    // A locked quality opens the sheet directly. A terminal error offers the login button.
    var pendingLoginRequest: AuthenticationRecoveryRequest? {
        playError == nil ? sourceSession.authenticationRecovery : nil
    }
    var lockedQualityNotice: String? { sourceSession.lockedQualityNotice }
    func clearQualityNotice() { sourceSession.clearQualityNotice() }

    var loginPluginID: String? {
        guard !currentRoom.isDirectStreamRoom, !PlaylistPlatformIdentity.isPlaylist(currentRoom.liveType) else { return nil }
        return SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId
    }

    func loginRequestForPlaybackError() -> AuthenticationRecoveryRequest? {
        if let request = sourceSession.authenticationRecovery {
            clearQualityNotice()
            return request
        }
        guard playError?.showsLoginAction == true, let loginPluginID else { return nil }
        return AuthenticationRecoveryRequest(pluginIDs: [loginPluginID])
    }

    private(set) var playerOption: PlayerOptions?
    var playbackSurfaceID: PlaybackSurfaceID?
    private(set) var playbackMediaRevision = 0
    private(set) var isPlaying = false
    private(set) var isOnDemand = false
    private(set) var engineState: PlaybackEngineState = .initialized
    private(set) var isHLSStream = false
    private(set) var hasCompanionAudio = false
    var canUseAirPlay: Bool { isHLSStream && !hasCompanionAudio }
    var showsQualitySelection: Bool {
        guard currentRoom.isDirectStreamRoom else { return true }
        guard let lines = currentRoomPlayArgs else { return false }
        return lines.count > 1 || lines.contains { $0.qualitys.count > 1 }
    }

    /// DLNA 接受电视可直接访问的媒体 URL，不复用 AirPlay 的 HLS 布尔值。
    var dlnaCastResource: DLNAMediaResource? {
        guard !hasCompanionAudio, let url = currentPlayURL else {
            return nil
        }

        let quality = sourceSession.currentQuality
        let format = quality.map { RoomPlaybackResolver.streamFormat(for: $0) } ?? .unknown
        let isLive = quality?.playbackHints?.isLive ?? (format != .hlsVod)
        let result = CastCompatibilityEvaluator.resource(
            url: url,
            title: currentRoom.roomTitle,
            streamFormat: format,
            isLive: isLive,
            headers: quality?.headers,
            userAgent: quality?.userAgent,
            // Header-dependent sources are served through the phone-side DLNA proxy.
            allowsHeaderDependentSource: true
        )
        return try? result.get()
    }

    var selectedPlayerKernel: PlayerKernel { PlayerSettingModel().playerKernel }

    @ObservationIgnored private var danmakuStatusTask: Task<Void, Never>?
    @ObservationIgnored private var danmakuRoom: LiveModel?
    @ObservationIgnored private var switchFailure: Error?
    @ObservationIgnored private var statusCheckTask: Task<Void, Never>?
    @ObservationIgnored private var resolvingFence: PlaybackCallbackFence?
    @ObservationIgnored private var pendingFinish: (
        layer: KSPlayerLayer, player: AnyObject, error: Error?, fence: PlaybackCallbackFence
    )?
    @ObservationIgnored var onPlayerReady: (@MainActor (KSPlayerLayer) -> Void)?
    @ObservationIgnored private(set) var playbackDiagnosticsEnded = false
    @ObservationIgnored private var playbackDiagnosticsSuspended = false
    @ObservationIgnored private weak var playerCoordinator: KSVideoPlayer.Coordinator?
    #if canImport(KSPlayer)
    @ObservationIgnored private let livePlayerCallbacks = LiveKSPlayerCallbacks()
    @ObservationIgnored private var playbackGeometryProbe: (@MainActor (KSPlayerLayer) -> Void)?
    #endif

    let playbackDiagnostics = PlaybackDiagnosticsSession()
    @ObservationIgnored private(set) lazy var recoveryCoordinator = PlaybackRecoveryFactory.make(
        host: self, config: .phone(stallMonitoringEnabled: true),
        diagnostics: playbackDiagnostics, observesMediaCallbacks: true
    )

    // This is the fence of the assigned media, not of an in-flight replacement.
    private(set) var callbackFence: PlaybackCallbackFence?
    func accepts(_ fence: PlaybackCallbackFence) -> Bool { sourceSession.accepts(fence) }

    var watchedPlayerLayer: KSPlayerLayer? {
        guard let callbackFence, accepts(callbackFence),
              let layer = playerCoordinator?.playerLayer, layer.url == currentPlayURL else { return nil }
        #if canImport(KSPlayer)
        guard livePlayerCallbacks.isBound(to: layer) else { return nil }
        #endif
        return layer
    }

    var startupStage: PlaybackStartupStage { playbackDiagnostics.startupStage }
    var recoveryNotice: PlaybackRecoveryNotice? { playbackDiagnostics.recoveryNotice }
    var hasObservedPlaybackProgress: Bool { playbackDiagnostics.hasCurrentSourceProgress }

    func hasPlaybackProgress(for layerURL: URL?) -> Bool {
        guard let currentPlayURL, layerURL == currentPlayURL else { return false }
        return hasObservedPlaybackProgress
    }

    func interruptPlaybackDiagnostics() {
        playbackDiagnosticsSuspended = true
        playbackDiagnostics.interruptStartup()
    }

    private func detachPlayerCallbacks() {
        callbackFence = nil
        resolvingFence = nil
        pendingFinish = nil
        onPlayerReady = nil
        statusCheckTask?.cancel()
        statusCheckTask = nil
        playerCoordinator?.onStateChanged = nil
        playerCoordinator?.onFinish = nil
        playerCoordinator = nil
        #if canImport(KSPlayer)
        livePlayerCallbacks.unbind()
        livePlayerCallbacks.onPlaybackTime = nil
        playbackGeometryProbe = nil
        #endif
        playerOption = nil
    }

    func endPlaybackDiagnostics() {
        playbackDiagnosticsEnded = true
        sourceSession.teardown()
        detachPlayerCallbacks()
        disconnectSocket()
        playbackDiagnostics.end()
    }

    // 弹幕相关属性
    private let danmakuSession = DanmakuSessionCoordinator()
    var danmuMessages = LiveChatHistory() {
        didSet {
            // A manual clear also discards arrivals waiting for their first publication.
            if danmuMessages.rows.isEmpty { cancelChatBatch() }
        }
    }
    @ObservationIgnored private var pendingChatMessages: [ChatMessage] = []
    @ObservationIgnored private var chatBatchTask: Task<Void, Never>?
    private(set) var danmakuConnectionStatus: DanmakuConnectionStatus?
    private(set) var danmakuConnectionIssue: String?
    private var danmakuFailureReason: String?
    var danmuCoordinator = DanmuView.Coordinator() // 屏幕弹幕协调器
    let danmuShootScheduler = DanmakuShootScheduler() // §6.2 去突发:把批量弹幕摊开逐条发射
    private let danmakuTranslationPipeline = DanmakuTranslationPipeline()
    private var isDanmakuTranslationSuspended = false
    var danmuSettings = DanmuSettingModel() // 弹幕设置模型
    private var danmuConnectionIntent = DanmakuConnectionIntent()
    var supportsDanmu: Bool {
        PlatformCapability.supports(.danmaku, for: currentRoom.liveType)
    }
    var showsInlineRoomSwitcher: Bool {
        currentRoom.isDirectStreamRoom && !supportsDanmu
    }

    init(room: LiveModel) {
        entryRoom = room
        KSOptions.isAutoPlay = true
        KSOptions.isSecondOpen = false
        KSOptions.canBackgroundPlay = PlayerSettingModel().enableBackgroundAudio
    }

    private var isPlaybackRecovering: Bool {
        if case .recovering = recoveryCoordinator.phase { return true }
        return false
    }

    // MARK: - 房间播放源

    func loadPlayURL() async {
        guard !Task.isCancelled, !playbackDiagnosticsEnded, currentPlayURL == nil else { return }
        #if DEBUG
        if let sample = PortraitLiveChatDemo.sample, currentRoom == PosterDemoPage.portraitLiveChat.room {
            // The local feed owns this room. Do not open a transport on source assignment.
            danmakuRoom = currentRoom
            sourceSession.applyResolvedPlayArgs(PosterDemoPage.chatPlayback(sample: sample))
            return
        }
        #endif
        guard let task = requestSource(.initial) else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private enum LoadReason { case initial, refresh, retry }

    @discardableResult
    private func requestSource(_ reason: LoadReason) -> Task<Void, Never>? {
        statusCheckTask?.cancel()
        let silent = reason == .refresh && currentPlayURL != nil && playError == nil && !sourceSession.isLiveEnded
        if !silent { playbackDiagnostics.fetchingSource() }
        let operationID = SupportDiagnosticsService.shared.recordAction(
            reason == .initial ? .openedRoom : .retriedPlayback,
            context: SupportDiagnosticActionContext.room(
                currentRoom.playbackDiagnosticRoom, additional: ["silentRefresh": String(silent)]
            )
        )
        let task = SupportDiagnosticContext.$operationID.withValue(operationID) {
            switch reason {
            case .initial: sourceSession.beginInitialLoad()
            case .refresh: sourceSession.refreshCurrentRoom(preservingSelection: true)
            case .retry: sourceSession.beginManualRetry()
            }
        }
        monitorRetainedMedia(during: task)
        return task
    }

    // The source session stages both resolution and preparation. Only a committed assignment
    // may disconnect chat or replace the room shown to the navigation transition.
    func switchRoom(to room: LiveModel) async throws {
        guard !playbackDiagnosticsEnded, !Task.isCancelled else { throw CancellationError() }
        guard room != currentRoom else {
            sourceSession.switchRoom(room)
            rebindRetainedMedia()
            return
        }
        statusCheckTask?.cancel()
        switchFailure = nil
        let operationID = SupportDiagnosticsService.shared.recordAction(
            .openedRoom, context: SupportDiagnosticActionContext.room(
                room.playbackDiagnosticRoom, additional: ["switchRoom": "true"]
            )
        )
        let task = SupportDiagnosticContext.$operationID.withValue(operationID) {
            sourceSession.switchRoom(room)
        }
        guard let task else { throw CancellationError() }
        monitorRetainedMedia(during: task)
        let request = sourceSession.requestGeneration
        let selection = sourceSession.selectionGeneration
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard request == sourceSession.requestGeneration, selection == sourceSession.selectionGeneration,
              !playbackDiagnosticsEnded else { throw CancellationError() }
        guard currentRoom == room else {
            if let switchFailure, !task.isCancelled, !Task.isCancelled { throw switchFailure }
            throw CancellationError()
        }
        try Task.checkCancellation()
    }

    func refreshPlayback() {
        guard let callbackFence, accepts(callbackFence) else { return }
        requestSource(.refresh)
    }

    func retryPlayback(resetPlayer: @MainActor () -> Void) {
        guard !playbackDiagnosticsEnded else { return }
        detachPlayerCallbacks()
        resetPlayer()
        engineState = .initialized
        isPlaying = false
        isHLSStream = false
        hasCompanionAudio = false
        requestSource(.retry)
    }

    enum PlaybackSelectionOrigin: String {
        case automatic
        case user
    }

    // Recovery uses the session's automatic selection policy, without presenting a login sheet.
    func changePlayUrl(cdnIndex: Int, urlIndex: Int) {
        guard let callbackFence, accepts(callbackFence) else { return }
        changePlayUrl(cdnIndex: cdnIndex, urlIndex: urlIndex, selectionOrigin: .automatic)
    }

    func changePlayUrl(cdnIndex: Int, urlIndex: Int, selectionOrigin: PlaybackSelectionOrigin) {
        guard !playbackDiagnosticsEnded, let args = currentRoomPlayArgs else { return }
        let previousSelection = sourceSession.selectionGeneration
        let operationID: UUID?
        if currentCdnIndex != cdnIndex || currentQualityIndex != urlIndex,
           let selection = RoomPlaybackResolver.selection(in: args, cdnIndex: cdnIndex, qualityIndex: urlIndex),
           !RoomPlaybackResolver.isLocked(selection.quality) {
            operationID = recordSelection(currentCdnIndex != cdnIndex ? .selectedLine : .selectedQuality,
                                          line: args[cdnIndex], selection: selection, origin: selectionOrigin)
        } else {
            operationID = nil
        }
        let task = SupportDiagnosticContext.$operationID.withValue(operationID) {
            switch selectionOrigin {
            case .user:
                sourceSession.selectQuality(cdnIndex: cdnIndex, qualityIndex: urlIndex)
            case .automatic:
                sourceSession.applyResolvedPlayArgs(args, preferredSelection: (cdnIndex, urlIndex))
            }
        }
        // Invalid or locked taps do not interrupt the mounted player or an outstanding request.
        guard previousSelection != sourceSession.selectionGeneration else { return }
        statusCheckTask?.cancel()
        if isLoading { playbackDiagnostics.interruptStartup() }
        monitorRetainedMedia(during: task)
    }

    private func assignSource(_ quality: LiveQualityDetail, url: URL, policy: RoomSourceSession.LiveReconnectPolicy) {
        resolvingFence = nil
        pendingFinish = nil
        let firstAssignment = danmakuRoom != currentRoom
        if firstAssignment, danmakuRoom != nil {
            disconnectSocket()
            danmuMessages.removeAll(keepingCapacity: true)
            danmuCoordinator.clear(resumeAfterClear: danmuSettings.showDanmu)
            subtitlePlayback.stop()
        }

        let options = KSPlayerRetryClassifier.makeRetryOptions(
            quality: quality,
            fallbackUserAgent: PlayerConstants.defaultUserAgent,
            liveReconnectPolicy: KSPlayerLiveReconnectPolicy(policy)
        ) { options in
            #if canImport(KSPlayer)
            // Avoid synchronous RemoteIO creation. The surface opts into PiP when ready.
            options.audioOutputType = AudioRendererPlayer.self
            #endif
            options.registerRemoteControll = false
            options.canStartPictureInPictureAutomaticallyFromInline = false
        }
        playerOption = options
        let plan = RoomPlaybackResolver.resolvePlan(selectedQuality: quality)
        isOnDemand = !plan.isLive
        hasCompanionAudio = plan.audioURL != nil
        isHLSStream = plan.isHLS
        playbackMediaRevision &+= 1
        let fence = sourceSession.callbackFence
        let recordsConfiguration = firstAssignment || callbackFence == nil
        callbackFence = fence
        if let args = currentRoomPlayArgs, args.indices.contains(currentCdnIndex) {
            let line = args[currentCdnIndex]
            playbackDiagnostics.sourceAssigned(
                pluginID: SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId ?? currentRoom.liveType.rawValue,
                lineID: line.cdn, line: currentCdnIndex, quality: currentQualityIndex
            )
            if playbackDiagnosticsSuspended { playbackDiagnostics.interruptStartup() }
            if recordsConfiguration, SupportDiagnosticContext.operationID != nil {
                let selection = RoomPlaybackSelection(cdnIndex: currentCdnIndex, qualityIndex: currentQualityIndex, quality: quality)
                recordSelection(.playbackConfigured, line: line, selection: selection, origin: .automatic)
            }
        }
        BugsnagBootstrap.setPlayerKernel(options.playerTypes.map(playerTypeName(for:)).joined(separator: ","))
        BugsnagBootstrap.setLiveContext(platform: currentRoom.liveType.rawValue,
                                       roomID: currentRoom.isDirectStreamRoom ? nil : currentRoom.roomId)
        #if canImport(KSPlayer)
        bindPlayerCallbacks(for: fence)
        // SwiftUI may coalesce intervening URLs. Reopen the mounted sender exactly once.
        if let layer = playerCoordinator?.playerLayer, layer.url == url {
            livePlayerCallbacks.reopen(layer, url: url, options: options)
        }
        #endif
        if firstAssignment {
            danmakuRoom = currentRoom
            getDanmuInfo()
        }
    }

    private func sourceFailed(in room: LiveModel, error: Error) {
        if room != currentRoom {
            switchFailure = error
        } else {
            playbackDiagnostics.sourceUnavailable()
        }
        rebindRetainedMedia()
    }

    // A retained player may finish during a staged switch or silent renewal. Capture
    // that event under the pending request, and discard it if a replacement commits.
    private func monitorRetainedMedia(during task: Task<Void, Never>?) {
        guard let task, currentPlayURL != nil else { return }
        let fence = sourceSession.callbackFence
        resolvingFence = fence
        pendingFinish = nil
        #if canImport(KSPlayer)
        bindPlayerCallbacks(for: fence)
        #endif
        Task { @MainActor [weak self] in
            await task.value
            // A cancelled resolution has neither a success nor a failure callback.
            guard let self, self.resolvingFence == fence, self.accepts(fence) else { return }
            self.rebindRetainedMedia()
        }
    }

    private func rebindRetainedMedia() {
        guard currentPlayURL != nil, !playbackDiagnosticsEnded else { return }
        let fence = sourceSession.callbackFence
        let finish = pendingFinish
        resolvingFence = nil
        pendingFinish = nil
        callbackFence = fence
        #if canImport(KSPlayer)
        bindPlayerCallbacks(for: fence)
        #endif
        if let finish, finish.fence == fence, finish.layer.player === finish.player {
            player(layer: finish.layer, finish: finish.error, for: finish.fence)
        }
    }

    @discardableResult
    private func recordSelection(
        _ action: SupportDiagnosticAction,
        line: LiveQualityModel,
        selection: RoomPlaybackSelection,
        origin: PlaybackSelectionOrigin
    ) -> UUID? {
        SupportDiagnosticsService.shared.recordAction(
            action,
            context: SupportDiagnosticActionContext.selection(
                room: currentRoom.playbackDiagnosticRoom,
                lineIndex: selection.cdnIndex,
                lineName: line.displayName ?? line.cdn,
                qualityIndex: selection.qualityIndex,
                qualityName: selection.quality.title,
                playerKernel: playerOption?.playerTypes.first.map(playerTypeName(for:)),
                additional: ["selection": origin.rawValue]
            )
        )
    }

    private func playerTypeName(for playerType: MediaPlayerProtocol.Type) -> String {
        String(describing: playerType)
            .replacingOccurrences(of: "AngelLiveDependencies.", with: "")
            .replacingOccurrences(of: "KSPlayer.", with: "")
    }

    #if canImport(KSPlayer)
    func setPlayerDelegate(
        playerCoordinator: KSVideoPlayer.Coordinator,
        onPlaybackGeometryProbe: (@MainActor (KSPlayerLayer) -> Void)? = nil
    ) {
        guard !playbackDiagnosticsEnded else { return }
        self.playerCoordinator = playerCoordinator
        playbackGeometryProbe = onPlaybackGeometryProbe
        if let fence = resolvingFence ?? callbackFence { bindPlayerCallbacks(for: fence) }
    }

    // One owner installs all three callbacks together, including on same-URL reopens.
    private func bindPlayerCallbacks(for fence: PlaybackCallbackFence) {
        guard let playerCoordinator else { return }
        if let layer = playerCoordinator.playerLayer { livePlayerCallbacks.bind(to: layer) }
        if resolvingFence == fence {
            playerCoordinator.onStateChanged = nil
            livePlayerCallbacks.onPlaybackTime = nil
            livePlayerCallbacks.diagnostics = nil
            playerCoordinator.onFinish = { [weak self] layer, error in
                guard let self, self.resolvingFence == fence, self.accepts(fence),
                      self.playerCoordinator?.playerLayer === layer, layer.url == self.currentPlayURL,
                      self.livePlayerCallbacks.isBound(to: layer) else { return }
                if self.pendingFinish?.player !== layer.player || self.pendingFinish?.error == nil || error != nil {
                    self.pendingFinish = (layer, layer.player, error, fence)
                }
            }
            return
        }
        livePlayerCallbacks.diagnostics = playbackDiagnostics
        var waitingForProgress = true
        let observeProgress = { @MainActor [weak self] in
            guard waitingForProgress, let self, self.accepts(fence), self.hasObservedPlaybackProgress else { return }
            waitingForProgress = false
            Task { @MainActor [weak self] in
                guard let self, self.accepts(fence) else { return }
                await self.sourceSession.markPlaybackStartedIfNeeded()
            }
        }
        playerCoordinator.onStateChanged = { [weak self] layer, state in
            guard let self else { return }
            self.player(layer: layer, state: state, for: fence)
            if state == .bufferFinished, self.watchedPlayerLayer === layer { observeProgress() }
        }
        playerCoordinator.onFinish = { [weak self] layer, error in
            self?.player(layer: layer, finish: error, for: fence)
        }
        livePlayerCallbacks.onPlaybackTime = { [weak self] layer, time, _ in
            guard let self, self.accepts(fence), self.watchedPlayerLayer === layer else { return }
            self.playbackDiagnostics.observeMediaTime(time, on: layer)
            self.playbackGeometryProbe?(layer)
            observeProgress()
        }
    }
    #endif

    // MARK: - 弹幕相关方法

    /// 检查平台是否支持弹幕
    func platformSupportsDanmu() -> Bool {
        supportsDanmu
    }

    /// 添加系统消息到聊天列表
    @MainActor
    func addSystemMessage(_ message: String) {
        let systemMsg = ChatMessage(
            userName: "系统",
            message: message,
            isSystemMessage: true
        )
        appendDanmuMessage(systemMsg)
    }

    /// 获取弹幕连接信息并连接
    @MainActor
    func getDanmuInfo() {
        guard !playbackDiagnosticsEnded else { return }
        let supported = platformSupportsDanmu()
        guard supported || !currentRoom.isDirectStreamRoom else { return }
        if supported, !danmuConnectionIntent.request() { return }

        let room = currentRoom
        let result = danmakuSession.start(
            for: room, supported: supported, delegate: self,
            isCurrent: { [weak self] in self?.playbackDiagnosticsEnded == false && self?.currentRoom == room },
            onCancelled: { [weak self] in self?.updateDanmakuConnectionStatus(nil) }
        ) { [weak self] error in
            Logger.error(error, message: "获取弹幕连接失败", category: .danmu)
            self?.updateDanmakuConnectionStatus(
                .failed,
                reason: String(localized: "无法获取弹幕连接信息。请检查网络，或重新进入直播间。")
            )
        }
        switch result {
        case .started: updateDanmakuConnectionStatus(.connecting)
        case .unsupported: addSystemMessage("当前平台不支持查看弹幕/评论")
        case .alreadyActive: break
        }
    }

    /// 断开弹幕连接
    @MainActor
    func disconnectSocket(preservingIntent: Bool = false) {
        if !preservingIntent { danmuConnectionIntent.stop() }
        danmakuSession.disconnect()

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline.reset()
        cancelChatBatch(keepPending: preservingIntent)

        updateDanmakuConnectionStatus(nil)
    }

    @MainActor
    private func updateDanmakuConnectionStatus(_ status: DanmakuConnectionStatus?, reason: String? = nil) {
        danmakuStatusTask?.cancel()
        danmakuStatusTask = nil
        danmakuConnectionStatus = status
        danmakuConnectionIssue = nil
        danmakuFailureReason = reason

        guard let duration = status?.visibleDuration else { return }
        danmakuStatusTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
                try Task.checkCancellation()
            } catch {
                return
            }
            self?.danmakuConnectionIssue = reason
            self?.danmakuConnectionStatus = nil
            self?.danmakuStatusTask = nil
        }
    }

    /// 进入后台时暂停弹幕更新，避免后台 UI 更新触发崩溃
    @MainActor
    func pauseDanmuUpdatesForBackground() {
        interruptPlaybackDiagnostics()
        danmuConnectionIntent.suspend()
        isDanmakuTranslationSuspended = true
        disconnectSocket(preservingIntent: true)
    }

    /// 回到前台时恢复弹幕连接（如果之前连接过）
    @MainActor
    func resumeDanmuUpdatesIfNeeded() {
        guard !playbackDiagnosticsEnded else { return }
        playbackDiagnosticsSuspended = false
        isDanmakuTranslationSuspended = false
        if chatBatchTask == nil { publishChatBatch() }
        guard danmuConnectionIntent.resume() else { return }
        getDanmuInfo()
    }

    @MainActor
    func updateAutoPictureInPicture() {
        #if canImport(KSPlayer)
        guard let layer = watchedPlayerLayer as? KSComplexPlayerLayer else { return }
        let ownsPictureInPicture = playbackSurfaceID.map {
            PlaybackSessionRegistry.shared.isOwner($0, of: .pictureInPicture)
        } ?? false
        let settings = PlayerSettingModel()
        KSPlayerInlinePictureInPicture.update(
            settings.enableAutoPiPOnBackground && !settings.mixWithOtherAudio && ownsPictureInPicture,
            on: layer
        )
        #endif
    }

    /// 切换弹幕显示状态
    @MainActor
    func toggleDanmuDisplay() {
        guard supportsDanmu else { return }
        setDanmuDisplay(!danmuSettings.showDanmu)
    }

    /// 设置弹幕显示状态（仅控制浮动弹幕，不影响聊天区域）
    @MainActor
    func setDanmuDisplay(_ enabled: Bool) {
        guard enabled != danmuSettings.showDanmu else { return }
        danmuSettings.showDanmu = enabled
        if enabled {
            danmuCoordinator.play()
        } else {
            danmuCoordinator.clear()
        }
        // 注意：不断开 WebSocket，让底部聊天区域继续接收消息
    }

    /// 添加弹幕消息到聊天列表
    @MainActor
    func addDanmuMessage(
        text: String,
        userName: String = "观众",
        segments: [DanmakuDisplaySegment]? = nil
    ) {
        let message = ChatMessage(
            userName: userName,
            message: text,
            segments: segments
        )
        appendDanmuMessage(message)
    }
    
    /// Only the list and vertical bubbles are batched. The overlay has its own scheduler.
    @MainActor
    private func appendDanmuMessage(_ message: ChatMessage) {
        // Compact a burst by whole windows instead of shifting every subsequent arrival.
        let capacity = PlayerConstants.maxDanmuMessageCount
        if pendingChatMessages.count == capacity * 2 { pendingChatMessages.removeFirst(capacity) }
        pendingChatMessages.append(message)
        guard chatBatchTask == nil, !isDanmakuTranslationSuspended else { return }
        chatBatchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.chatBatchTask = nil
            self.publishChatBatch()
        }
    }

    @MainActor
    private func publishChatBatch() {
        guard !pendingChatMessages.isEmpty else { return }
        danmuMessages.append(pendingChatMessages)
        pendingChatMessages.removeAll(keepingCapacity: true)
    }

    @MainActor
    private func cancelChatBatch(keepPending: Bool = false) {
        chatBatchTask?.cancel()
        chatBatchTask = nil
        if !keepPending { pendingChatMessages.removeAll() }
    }
}

// MARK: - WebSocketConnectionDelegate
extension RoomInfoViewModel: WebSocketConnectionDelegate {
    func webSocketDidConnect() {
        updateDanmakuConnectionStatus(.connected)
        Logger.info("弹幕服务已连接", category: .danmu)
    }

    func webSocketDidDisconnect(error: Error?) {
        let reason: String
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost:
            reason = String(localized: "网络连接已断开。请检查网络。")
        case .timedOut:
            reason = String(localized: "弹幕连接超时。请检查网络，或重新进入直播间。")
        default:
            reason = String(localized: "弹幕服务已断开。可以重新进入直播间重试。")
        }
        updateDanmakuConnectionStatus(.failed, reason: reason)
        if let error {
            Logger.error(error, message: "弹幕服务断开", category: .danmu)
        }
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        // The same reconnect cycle keeps its status or issue until a new event arrives.
        guard attempt == 1 else { return }
        updateDanmakuConnectionStatus(
            .reconnecting,
            reason: danmakuFailureReason ?? String(localized: "正在尝试恢复弹幕连接。")
        )
    }

    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        danmakuTranslationPipeline.ingest(
            message,
            danmuSettings: danmuSettings,
            isTranslationSuspended: isDanmakuTranslationSuspended,
            onNativeTranslationFailure: { [weak self] _ in
                self?.addSystemMessage("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
            }
        ) { [weak self] translatedMessage in
            self?.deliverDanmakuMessage(translatedMessage)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        // 将弹幕消息添加到聊天列表（底部气泡）
        addDanmuMessage(
            text: message.text,
            userName: message.nickname,
            segments: message.segments
        )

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

// MARK: - KSPlayer and playback recovery

extension RoomInfoViewModel: PlaybackRecoveryHost {
    private func player(layer: KSPlayerLayer, state: KSPlayerState, for fence: PlaybackCallbackFence) {
        guard accepts(fence), callbackFence == fence, playerCoordinator?.playerLayer === layer,
              layer.url == currentPlayURL else { return }
        #if canImport(KSPlayer)
        // Engine fallback can replace the sender while keeping the same layer.
        livePlayerCallbacks.bind(to: layer)
        #endif
        let engine = mapKSPlayerEngineState(state)
        isPlaying = layer.player.isPlaying
        engineState = engine
        playbackDiagnostics.engineStateChanged(engine, isPlaying: isPlaying)
        #if canImport(KSPlayer)
        playbackDiagnostics.observeMediaState(state, on: layer)
        #endif
        recoveryCoordinator.stateChanged(engine)

        guard state == .readyToPlay else { return }
        updateAutoPictureInPicture()
        onPlayerReady?(layer)
        // The layer clears system metadata while initializing each new item.
        if let playbackSurfaceID {
            NowPlayingManager.update(room: currentRoom, isPlaying: isPlaying, surfaceID: playbackSurfaceID)
        }
    }

    private func player(layer: KSPlayerLayer, finish error: Error?, for fence: PlaybackCallbackFence) {
        guard accepts(fence), watchedPlayerLayer === layer else { return }
        switch KSPlayerRetryClassifier.classify(error) {
        case .cancelled:
            return
        case .streamEnded:
            if let error, error.isNotLive {
                sourceSession.reportPlaybackFailure(error, for: fence)
            } else {
                // A finite stream's EOF is normal, including when reported as a decoder error.
                recoveryCoordinator.finished(error: recoveryCoordinator.isLive ? error : nil)
            }
        case .transientNetworkIO:
            recoveryCoordinator.finished(error: error)
        case .authenticationRequired:
            guard let error else { return }
            if !error.isAuthRequired, let loginPluginID {
                sourceSession.reportPlaybackFailure(
                    PluginAuthenticationRequiredError(pluginIDs: [loginPluginID]), for: fence
                )
            } else {
                sourceSession.reportPlaybackFailure(error, for: fence)
            }
        case .fatalDecode, .unknown:
            if let error { checkLiveStatusOnError(error: error, for: fence) }
        }
    }

    func checkLiveStatusOnError(error: Error) {
        guard let callbackFence else { return }
        checkLiveStatusOnError(error: error, for: callbackFence)
    }

    private func checkLiveStatusOnError(error: Error, for fence: PlaybackCallbackFence) {
        guard accepts(fence), !isPlaybackRecovering else { return }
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
                ? LiveParsePluginError.standardized(.init(code: .notLive, message: "主播已下播"))
                : error
            self.sourceSession.reportPlaybackFailure(failure, for: fence)
        }
    }

    func nextCdnIndex() -> Int? {
        guard let callbackFence, accepts(callbackFence),
              let args = currentRoomPlayArgs, args.count > 1 else { return nil }
        return (currentCdnIndex + 1) % args.count
    }
}
