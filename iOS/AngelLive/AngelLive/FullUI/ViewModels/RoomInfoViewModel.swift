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

/// 播放器显示状态
enum PlayerDisplayState {
    case loading
    case playing
    case error
    case streamerOffline  // 主播已下播
}

enum RoomSwitchError: LocalizedError {
    case unsupportedPlatform
    case noPlayableSource

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "暂不支持该直播平台"
        case .noPlayableSource:
            return "这个直播间暂无可用播放源"
        }
    }
}

// MARK: - 播放器常量配置
private enum PlayerConstants {
    /// 弹幕消息最大数量限制
    static let maxDanmuMessageCount = 100
    /// 默认 User-Agent
    static let defaultUserAgent = "libmpv"
}

@Observable
final class RoomInfoViewModel {
    let subtitlePlayback = LiveSubtitlePlaybackState()
    var currentRoom: LiveModel
    var currentPlayURL: URL?
    private(set) var playbackMediaRevision = 0
    var isLoading = false
    var playError: Error?
    var playErrorMessage: String?
    var displayState: PlayerDisplayState = .loading  // 播放器显示状态
    /// 画质面板点击「登录后可用」档位后，请求外层播放页弹出登录（登录协议 v1 authLimit）
    var pendingLoginRequest: AuthenticationRecoveryRequest?
    /// 点击会员等无法切换的锁定档位时的提示，由播放页以 toast 展示后清空
    var lockedQualityNotice: String?
    /// 防止并发/重复请求播放地址
    private var isFetchingPlayURL = false
    /// 是否已成功加载过当前房间的播放地址
    private var hasLoadedPlayURL = false

    // 播放器相关属性
    var playerOption: PlayerOptions
    var playbackSurfaceID: PlaybackSurfaceID?
    var currentRoomPlayArgs: [LiveQualityModel]?
    var currentPlayQualityString = "清晰度"
    var currentPlayQualityQn = 0
    var currentCdnIndex = 0  // 当前选中的线路索引
    var currentQualityIndex = 0  // 当前选中的清晰度索引
    var isPlaying = false
    private(set) var isOnDemand = false
    /// KSPlayer state normalized for shared recovery and presentation logic.
    private(set) var engineState: PlaybackEngineState = .initialized
    var isHLSStream = false  // 当前是否为 HLS 流（支持 AirPlay 投屏）
    private(set) var hasCompanionAudio = false
    var canUseAirPlay: Bool { isHLSStream && !hasCompanionAudio }

    /// DLNA 接受电视可直接访问的媒体 URL，不复用 AirPlay 的 HLS 布尔值。
    var dlnaCastResource: DLNAMediaResource? {
        guard !hasCompanionAudio, let url = currentPlayURL else {
            return nil
        }

        let selection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs,
            cdnIndex: currentCdnIndex,
            qualityIndex: currentQualityIndex
        )
        let format = selection.map { RoomPlaybackResolver.streamFormat(for: $0.quality) } ?? .unknown
        let isLive = selection?.quality.playbackHints?.isLive ?? (format != .hlsVod)
        let result = CastCompatibilityEvaluator.resource(
            url: url,
            title: currentRoom.roomTitle,
            streamFormat: format,
            isLive: isLive,
            headers: selection?.quality.headers,
            userAgent: selection?.quality.userAgent,
            // Header-dependent sources are served through the phone-side DLNA proxy.
            allowsHeaderDependentSource: true
        )
        return try? result.get()
    }

    var selectedPlayerKernel: PlayerKernel {
        PlayerKernelSupport.resolvedKernel(for: PlayerSettingModel().playerKernel)
    }

    var usesVLCKernel: Bool {
        selectedPlayerKernel == .vlc4
    }
    
    /// 需要重新取流的清晰度切换任务，用于取消之前的请求
    private var qualitySwitchTask: Task<Void, Never>?
    private var danmuConnectionTask: Task<Void, Never>?
    @ObservationIgnored private var danmakuStatusTask: Task<Void, Never>?

    // MARK: - 统一播放恢复协调器
    /// 卡顿检测 + 自动恢复的单一状态机,替换原 stall watchdog + managed retry(修 Bug A/B)。
    /// 状态机本体在 AngelLiveCore(可单测);这里只做事件发射、动作映射与采样。
    /// 当前监视的 playerLayer,供 sample provider 读取 KSPlayer dynamicInfo。
    weak var watchedPlayerLayer: KSPlayerLayer?
    @ObservationIgnored private var _recoveryCoordinator: PlaybackRecoveryCoordinator?
    private var _playbackDiagnostics: PlaybackDiagnosticsSession?
    @ObservationIgnored private var playbackSelectionGeneration = UUID()
    @ObservationIgnored private var playbackRequestGeneration = UUID()
    @ObservationIgnored private var playbackDiagnosticsEnded = false
    @ObservationIgnored private var playbackDiagnosticsSuspended = false
    @ObservationIgnored private var reconnectPlayhead: TimeInterval?
    private var awaitingReconnectProgress = false

    @MainActor
    var playbackDiagnostics: PlaybackDiagnosticsSession {
        if let session = _playbackDiagnostics { return session }
        let session = PlaybackDiagnosticsSession()
        _playbackDiagnostics = session
        return session
    }

    @MainActor var startupStage: PlaybackStartupStage { playbackDiagnostics.startupStage }
    @MainActor var recoveryNotice: PlaybackRecoveryNotice? { playbackDiagnostics.recoveryNotice }
    @MainActor var isResolvingPlaybackSource: Bool { isFetchingPlayURL && startupStage == .fetchingSource }
    @MainActor var hasObservedPlaybackProgress: Bool {
        playbackDiagnostics.hasStartedPlayback && !awaitingReconnectProgress
    }

    @MainActor
    func hasPlaybackProgress(for layerURL: URL?) -> Bool {
        guard let currentPlayURL, layerURL == currentPlayURL else { return false }
        return hasObservedPlaybackProgress
    }

    #if canImport(KSPlayer)
    @MainActor
    func observeReconnectProgress(on layer: KSPlayerLayer) {
        guard awaitingReconnectProgress, layer === watchedPlayerLayer,
              layer.url == currentPlayURL, layer.player.isPlaying else { return }
        let playhead = layer.player.currentPlaybackTime
        guard playhead.isFinite else { return }
        // The diagnostics flag sticks for a whole room. A replacement source
        // must show its own forward progress, including reconnections to the same URL.
        if let reconnectPlayhead, playhead > reconnectPlayhead + 0.05 {
            awaitingReconnectProgress = false
            self.reconnectPlayhead = nil
        } else {
            reconnectPlayhead = playhead
        }
    }
    #endif

    @MainActor
    func interruptPlaybackDiagnostics() {
        playbackDiagnosticsSuspended = true
        _playbackDiagnostics?.interruptStartup()
    }

    @MainActor
    func endPlaybackDiagnostics() {
        playbackDiagnosticsEnded = true
        playbackSelectionGeneration = UUID()
        playbackRequestGeneration = UUID()
        _playbackDiagnostics?.end()
    }

    @MainActor
    private func recordAssignedSource() {
        playbackMediaRevision &+= 1
        guard !playbackDiagnosticsEnded,
              let args = currentRoomPlayArgs, args.indices.contains(currentCdnIndex) else { return }
        awaitingReconnectProgress = playbackDiagnostics.hasStartedPlayback
        reconnectPlayhead = nil
        playbackDiagnostics.sourceAssigned(
            pluginID: SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId ?? currentRoom.liveType.rawValue,
            lineID: args[currentCdnIndex].cdn,
            line: currentCdnIndex,
            quality: currentQualityIndex
        )
        if playbackDiagnosticsSuspended { playbackDiagnostics.interruptStartup() }
    }

    /// 懒构造(协调器 init 为 @MainActor;@Observable 不支持 lazy 存储属性,故手写)。
    @MainActor
    var recoveryCoordinator: PlaybackRecoveryCoordinator {
        if let c = _recoveryCoordinator { return c }
        let c = makeRecoveryCoordinator()
        _recoveryCoordinator = c
        return c
    }

    @MainActor
    private func makeRecoveryCoordinator() -> PlaybackRecoveryCoordinator {
        // KSAVPlayer / VLC 路径有清晰 .failed 走 fallback,关 stall 监控避免误判;
        // 起播超时仍由协调器按会话记次。动作映射与采样统一在 AngelLiveDependencies 的共享工厂。
        let config = RecoveryConfig.phone(stallMonitoringEnabled: !usesVLCKernel)
        return PlaybackRecoveryFactory.make(host: self, config: config, diagnostics: playbackDiagnostics)
    }

    /// KSPlayerState(8 case)→ 协调器抽象状态(转发共享映射,保留旧调用点命名)。
    private func mapEngineState(_ state: KSPlayerState) -> PlaybackEngineState {
        mapKSPlayerEngineState(state)
    }

    // 弹幕相关属性
    var socketConnection: WebSocketConnection?
    var httpPollingConnection: HTTPPollingDanmakuConnection?  // HTTP 轮询连接
    var danmuMessages: [ChatMessage] = []
    private var danmuServerIsConnected = false
    private var danmuServerIsLoading = false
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

    init(room: LiveModel) {
        self.currentRoom = room

        // 初始化播放器选项
        KSOptions.isAutoPlay = true
        // 关闭双路自动重开，避免在弱网/失败时频繁重连导致 stop 循环
        KSOptions.isSecondOpen = false
        // 根据用户设置启用后台播放
        KSOptions.canBackgroundPlay = PlayerSettingModel().enableBackgroundAudio
        let option = PlayerOptions()
        #if canImport(KSPlayer)
        // Avoid AVAudioEngine's synchronous RemoteIO creation when opening a room.
        // The output and its PCM layout belong to this session, not global defaults.
        option.audioOutputType = AudioRendererPlayer.self
        #endif
        option.userAgent = "libmpv"
        option.registerRemoteControll = false
//        option.allowsExternalPlayback = true  //启用 AirPlay 和外部播放
        // The eligible playback surface opts in when its controller is ready.
        option.canStartPictureInPictureAutomaticallyFromInline = false
        self.playerOption = option
    }

    /// 恢复协调器是否正在自动续播(重新取参/切源)。用于静默刷新,避免全屏错误页打断。
    @MainActor
    private var isPlaybackRecovering: Bool {
        if case .recovering = recoveryCoordinator.phase { return true }
        return false
    }

    // 加载播放地址
    @MainActor
    func loadPlayURL(force: Bool = false) async {
        // 避免重复触发导致接口被频繁调用
        guard !isFetchingPlayURL else { return }
        // 已经加载过且不强制刷新时直接返回
        guard force || !hasLoadedPlayURL else { return }

        isFetchingPlayURL = true
        defer { isFetchingPlayURL = false }

        // 已在播时的强制刷新(含恢复阶梯 reloadPlayArgs):静默取新 URL,不全屏 loading/清错误态抢 UI
        let silentRefresh = force && hasLoadedPlayURL && currentPlayURL != nil
        if !silentRefresh {
            isLoading = true
            playError = nil
            playErrorMessage = nil
        }
        let operationID = SupportDiagnosticsService.shared.recordAction(
            force ? .retriedPlayback : .openedRoom,
            context: SupportDiagnosticActionContext.room(
                currentRoom,
                additional: ["silentRefresh": String(silentRefresh)]
            )
        )
        await SupportDiagnosticContext.$operationID.withValue(operationID) {
            await getPlayArgs(silent: silentRefresh)
        }
    }

    /// 先完整准备目标房间的播放参数，成功后再提交，切换失败时保留当前直播。
    @MainActor
    func switchRoom(to room: LiveModel) async throws {
        guard room != currentRoom else { return }
        guard let platform = SandboxPluginCatalog.platform(for: room.liveType) else {
            throw RoomSwitchError.unsupportedPlatform
        }

        let operationID = SupportDiagnosticsService.shared.recordAction(
            .openedRoom,
            context: SupportDiagnosticActionContext.room(room, additional: ["switchRoom": "true"])
        )
        let fetchedArgs = try await SupportDiagnosticContext.$operationID.withValue(operationID) {
            try await LiveParseJSPlatformManager.getPlayArgs(
                platform: platform,
                roomId: room.roomId,
                userId: room.userId
            )
        }
        try Task.checkCancellation()

        // 准备与提交使用同一首次选择，避免先重取最高档、提交时又切到偏好档。
        let preference = PlayerSettingModel().defaultPlaybackQuality
        let pluginID = platform.pluginId
        let preferredIndex = await CDNPreferenceStore.shared.preferredIndex(in: fetchedArgs, pluginID: pluginID) ?? 0
        try Task.checkCancellation()
        let automatic = RoomPlaybackResolver.initialSelection(
            in: fetchedArgs,
            preferredCdnIndex: preferredIndex,
            preference: preference
        )
        guard let selection = RoomPlaybackResolver.selection(
            in: fetchedArgs,
            cdnIndex: automatic.cdnIndex,
            qualityIndex: automatic.qualityIndex
        ) ?? RoomPlaybackResolver.firstSelection(in: fetchedArgs) else {
            throw RoomSwitchError.noPlayableSource
        }

        var stagedArgs = fetchedArgs
        if RoomPlaybackResolver.requiresRefreshOnSelect(selection.quality) {
            var preparedQuality = try await SupportDiagnosticContext.$operationID.withValue(operationID) {
                try await RoomPlaybackPreparer.prepare(
                    roomId: room.roomId,
                    cdn: stagedArgs[selection.cdnIndex],
                    quality: selection.quality,
                    plugin: platform
                )
            }
            try Task.checkCancellation()

            var hints = preparedQuality.playbackHints ?? LivePlaybackHints()
            hints.selectionBehavior = .direct
            preparedQuality.playbackHints = hints
            stagedArgs[selection.cdnIndex].qualitys[selection.qualityIndex] = preparedQuality
        }

        guard RoomPlaybackResolver.firstPlayableURL(from: stagedArgs) != nil else {
            throw RoomSwitchError.noPlayableSource
        }
        try Task.checkCancellation()

        qualitySwitchTask?.cancel()
        disconnectSocket()
        danmuMessages.removeAll(keepingCapacity: true)
        danmuCoordinator.clear(resumeAfterClear: danmuSettings.showDanmu)

        subtitlePlayback.stop()
        currentRoom = room
        isOnDemand = false
        _playbackDiagnostics?.end()
        _playbackDiagnostics = nil
        awaitingReconnectProgress = false
        reconnectPlayhead = nil
        _recoveryCoordinator?.stop()
        _recoveryCoordinator = nil
        playbackDiagnosticsEnded = false
        playbackRequestGeneration = UUID()
        playbackSelectionGeneration = UUID()
        currentRoomPlayArgs = nil
        currentCdnIndex = 0
        currentQualityIndex = 0
        currentPlayQualityString = "清晰度"
        currentPlayQualityQn = 0
        playError = nil
        playErrorMessage = nil
        displayState = .playing
        isFetchingPlayURL = false
        hasLoadedPlayURL = false
        isLoading = true

        await SupportDiagnosticContext.$operationID.withValue(operationID) {
            await updateCurrentRoomPlayArgs(stagedArgs, initialSelection: automatic)
        }
        if !Task.isCancelled, !playbackDiagnosticsEnded {
            recoveryCoordinator.start()
        }
    }

    // 获取播放参数
    @MainActor
    func getPlayArgs(silent: Bool = false) async {
        guard !playbackDiagnosticsEnded else { return }
        let requestGeneration = UUID()
        playbackRequestGeneration = requestGeneration
        playbackDiagnostics.fetchingSource()
        if !silent {
            isLoading = true
        }
        do {
            guard let platform = SandboxPluginCatalog.platform(for: currentRoom.liveType) else {
                throw LiveParseError.liveParseError("不支持的平台", "\(currentRoom.liveType)")
            }
            let playArgs = try await LiveParseJSPlatformManager.getPlayArgs(platform: platform, roomId: currentRoom.roomId, userId: currentRoom.userId)
            guard !Task.isCancelled, requestGeneration == playbackRequestGeneration,
                  !playbackDiagnosticsEnded else { return }
            await updateCurrentRoomPlayArgs(playArgs)
        } catch {
            guard !Task.isCancelled, requestGeneration == playbackRequestGeneration,
                  !playbackDiagnosticsEnded else { return }
            playbackDiagnostics.sourceUnavailable()
            await MainActor.run {
                self.isLoading = false
                // 恢复过程中取参失败:交给协调器继续阶梯,不立刻进错误页
                if silent || self.isPlaybackRecovering {
                    Logger.warning("[PlayerFlow] silent getPlayArgs failed: \(error.localizedDescription)", category: .player)
                    return
                }
                // 插件明确返回 NOT_LIVE：显示已下播状态，而不是错误页
                if error.isNotLive {
                    self.displayState = .streamerOffline
                    return
                }
                self.playError = error
                self.playErrorMessage = "获取播放地址失败"
            }
        }
    }

    @MainActor
    func updateCurrentRoomPlayArgs(
        _ playArgs: [LiveQualityModel],
        initialSelection: (cdnIndex: Int, qualityIndex: Int)? = nil
    ) async {
        guard !Task.isCancelled, !playbackDiagnosticsEnded else { return }
        let selectionGeneration = playbackSelectionGeneration
        let requestGeneration = playbackRequestGeneration
        var preferredIndex = currentCdnIndex
        if !hasLoadedPlayURL, initialSelection == nil {
            let pluginID = SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId ?? currentRoom.liveType.rawValue
            if let learned = await CDNPreferenceStore.shared.preferredIndex(in: playArgs, pluginID: pluginID) {
                preferredIndex = learned
            }
            guard !Task.isCancelled, !playbackDiagnosticsEnded,
                  selectionGeneration == playbackSelectionGeneration,
                  requestGeneration == playbackRequestGeneration else { return }
            if preferredIndex != currentCdnIndex {
                playbackDiagnostics.preferenceApplied(originalIndex: currentCdnIndex, chosenIndex: preferredIndex)
            }
        }
        self.currentRoomPlayArgs = playArgs
        if playArgs.count == 0 {
            playbackDiagnostics.sourceUnavailable()
            self.isLoading = false
            if !isPlaybackRecovering {
                self.playErrorMessage = "暂无可用的播放源"
            }
            return
        }

        // 重新取参后尽量保持当前线路/清晰度,避免无感续播跳回默认档
        // 自动选择跳过插件标记为登录/会员才能看的档位（全部被锁时保持原逻辑）
        let firstLoad = !hasLoadedPlayURL
        let clamped = if firstLoad {
            initialSelection ?? RoomPlaybackResolver.initialSelection(
                in: playArgs,
                preferredCdnIndex: preferredIndex,
                preference: PlayerSettingModel().defaultPlaybackQuality
            )
        } else {
            RoomPlaybackResolver.automaticSelection(
                in: playArgs,
                preferredCdnIndex: preferredIndex,
                preferredQualityIndex: currentQualityIndex
            )
        }
        self.changePlayUrl(
            cdnIndex: clamped.cdnIndex,
            urlIndex: clamped.qualityIndex,
            selectionOrigin: .automatic
        )

        // 已成功获取到播放参数，标记已加载
        hasLoadedPlayURL = true

        // 仅首次进房拉弹幕;续播重取参数不重连弹幕,避免聊天区闪断
        if firstLoad {
            getDanmuInfo()
        }
    }
    
    // MARK: - HLS 流查找辅助方法
    
    /// 在播放参数中查找 HLS 流
    /// - Returns: 找到的 HLS 清晰度详情，如果没有则返回 nil
    private func findHLSQuality() -> LiveQualityDetail? {
        RoomPlaybackResolver.findHLSQuality(in: currentRoomPlayArgs)
    }
    
    /// 在播放参数中查找第一个可用的清晰度
    /// - Returns: 第一个可用的清晰度详情
    private func findFirstQuality() -> LiveQualityDetail? {
        RoomPlaybackResolver.findFirstQuality(in: currentRoomPlayArgs)
    }

    // 切换清晰度
    /// 用户点击被插件标记 authLimit 的档位：login_required 请求登录，其余只提示。
    /// - Returns: true 表示已拦截，调用方不再切换。
    @MainActor
    private func interceptLockedQualitySelection(cdnIndex: Int, urlIndex: Int) -> Bool {
        guard let selection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs,
            cdnIndex: cdnIndex,
            qualityIndex: urlIndex
        ), let action = RoomPlaybackResolver.lockAction(for: selection.quality) else {
            return false
        }
        switch action {
        case .requestLogin(let message):
            if let pluginId = SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId {
                pendingLoginRequest = AuthenticationRecoveryRequest(pluginIDs: [pluginId])
            } else {
                lockedQualityNotice = message
            }
        case .showMessage(let message):
            lockedQualityNotice = message
        }
        return true
    }

    @MainActor
    func changePlayUrl(cdnIndex: Int, urlIndex: Int) {
        // 恢复协调器的自动切换：同线路内跳过被锁定的档位
        let target = currentRoomPlayArgs.map {
            RoomPlaybackResolver.automaticSelection(
                in: $0,
                preferredCdnIndex: cdnIndex,
                preferredQualityIndex: urlIndex,
                allowsOtherCDN: false
            )
        } ?? (cdnIndex: cdnIndex, qualityIndex: urlIndex)
        changePlayUrl(cdnIndex: target.cdnIndex, urlIndex: target.qualityIndex, selectionOrigin: .automatic)
    }

    @MainActor
    func changePlayUrl(
        cdnIndex: Int,
        urlIndex: Int,
        selectionOrigin: PlaybackSelectionOrigin
    ) {
        // 用户点击被锁定的档位：引导登录或提示，不切换
        if selectionOrigin == .user, interceptLockedQualitySelection(cdnIndex: cdnIndex, urlIndex: urlIndex) {
            return
        }
        playbackSelectionGeneration = UUID()
        playbackDiagnostics.interruptStartup()
        guard let playArgs = currentRoomPlayArgs, !playArgs.isEmpty,
              cdnIndex < playArgs.count else {
            isLoading = false
            return
        }

        let currentCdn = playArgs[cdnIndex]
        guard urlIndex < currentCdn.qualitys.count else { return }

        let selectionOperationID: UUID?
        if currentPlayURL != nil, currentCdnIndex != cdnIndex || currentQualityIndex != urlIndex {
            selectionOperationID = SupportDiagnosticsService.shared.recordAction(
                currentCdnIndex != cdnIndex ? .selectedLine : .selectedQuality,
                context: SupportDiagnosticActionContext.selection(
                    room: currentRoom,
                    lineIndex: cdnIndex,
                    lineName: currentCdn.displayName ?? currentCdn.cdn,
                    qualityIndex: urlIndex,
                    qualityName: currentCdn.qualitys[urlIndex].title,
                    playerKernel: diagnosticPlayerKernel,
                    additional: ["selection": selectionOrigin.rawValue]
                )
            )
        } else {
            selectionOperationID = nil
        }

        // 逻辑会话 = 本次进房(roomId)。同 key 时 applyEpisode 早退,
        // 故协调器自身的 switchCDN/refreshSameURL/reloadPlayArgs 不会重置熔断预算;
        // 仅首次进房真正复位,重进房间为新 VM+新协调器。
        recoveryCoordinator.episodeChanged(streamKey: currentRoom.roomId)

        let tappedSelection = RoomPlaybackResolver.selection(
            in: playArgs,
            cdnIndex: cdnIndex,
            qualityIndex: urlIndex
        )
        let currentQuality = currentCdn.qualitys[urlIndex]
        if RoomPlaybackResolver.requiresRefreshOnSelect(currentQuality) {
            let debugContext = RoomPlaybackDebugContext(
                tappedSelection: tappedSelection,
                effectiveSelection: tappedSelection
            )
            currentPlayQualityString = PlaybackDisplay.qualityTitle(currentQuality, in: playArgs)
            currentPlayQualityQn = currentQuality.qn
            self.currentCdnIndex = cdnIndex
            self.currentQualityIndex = urlIndex

            // 在 applyPlayURL 之前先决定播放内核，避免首次起播沿用 PlayerOptions 默认 [KSAVPlayer]
            // 导致 FLV 流被 AVPlayer 收到后报 AVError -11850(serverIncorrectlyConfigured) 卡住。
            let resolved = resolvePlayerTypes(quality: currentQuality, cdnIndex: cdnIndex, urlIndex: urlIndex)
            playerOption.playerTypes = resolved.playerTypes
            isHLSStream = resolved.isHLS
            recordAutomaticPlaybackConfiguration(
                cdn: currentCdn,
                quality: currentQuality,
                cdnIndex: cdnIndex,
                qualityIndex: urlIndex
            )

            applyPlayURL(
                quality: currentQuality,
                cdn: currentCdn,
                cdnIndex: cdnIndex,
                urlIndex: urlIndex,
                debugContext: debugContext,
                diagnosticOperationID: selectionOperationID
            )
            return
        }

        let resolved = resolvePlayerTypes(quality: currentQuality, cdnIndex: cdnIndex, urlIndex: urlIndex)
        let effectiveSelection = resolved.resolvedSelection ?? tappedSelection
        let effectiveQuality = effectiveSelection?.quality ?? currentQuality
        let effectiveDisplayTitle = PlaybackDisplay.qualityTitle(effectiveQuality, in: playArgs)
        let debugContext = RoomPlaybackDebugContext(
            tappedSelection: tappedSelection,
            effectiveSelection: effectiveSelection
        )

        currentPlayQualityString = effectiveDisplayTitle
        currentPlayQualityQn = effectiveQuality.qn
        self.currentCdnIndex = effectiveSelection?.cdnIndex ?? cdnIndex
        self.currentQualityIndex = effectiveSelection?.qualityIndex ?? urlIndex

        // 1. 决定播放器类型
        playerOption.playerTypes = resolved.playerTypes
        isHLSStream = resolved.isHLS
        let effectiveCdn = effectiveSelection.map { playArgs[$0.cdnIndex] } ?? currentCdn
        recordAutomaticPlaybackConfiguration(
            cdn: effectiveCdn,
            quality: effectiveQuality,
            cdnIndex: self.currentCdnIndex,
            qualityIndex: self.currentQualityIndex
        )

        // 如果已经通过 HLS 查找确定了播放地址，直接返回
        if let resolvedURL = resolved.overrideURL {
            currentPlayQualityString = resolved.overrideTitle ?? effectiveDisplayTitle
            assignCurrentPlayURL(resolvedURL, source: "resolved", debugContext: debugContext)
            isLoading = false
            return
        }

        // 2. 设置播放地址（部分平台需要异步重新请求）
        applyPlayURL(
            quality: effectiveQuality,
            cdn: effectiveCdn,
            cdnIndex: self.currentCdnIndex,
            urlIndex: self.currentQualityIndex,
            debugContext: debugContext,
            diagnosticOperationID: selectionOperationID
        )
    }

    enum PlaybackSelectionOrigin: String {
        case automatic
        case user
    }

    @MainActor
    private func recordAutomaticPlaybackConfiguration(
        cdn: LiveQualityModel,
        quality: LiveQualityDetail,
        cdnIndex: Int,
        qualityIndex: Int
    ) {
        guard currentPlayURL == nil, SupportDiagnosticContext.operationID != nil else { return }
        SupportDiagnosticsService.shared.recordAction(
            .playbackConfigured,
            context: SupportDiagnosticActionContext.selection(
                room: currentRoom,
                lineIndex: cdnIndex,
                lineName: cdn.displayName ?? cdn.cdn,
                qualityIndex: qualityIndex,
                qualityName: quality.title,
                playerKernel: diagnosticPlayerKernel,
                additional: ["selection": "automatic"]
            )
        )
    }

    private var diagnosticPlayerKernel: String? {
        playerOption.playerTypes.first.map(playerTypeName(for:))
    }

    // MARK: - 播放器类型决策

    private struct PlayerTypeResult {
        let playerTypes: [MediaPlayerProtocol.Type]
        let isHLS: Bool
        /// 某些分支会直接确定播放地址（如 HLS 资源查找）
        var overrideURL: URL?
        var overrideTitle: String?
        var resolvedSelection: RoomPlaybackSelection?
    }

    @MainActor
    private func resolvePlayerTypes(quality: LiveQualityDetail, cdnIndex: Int, urlIndex: Int) -> PlayerTypeResult {
        let applied = KSPlayerSessionConfigurator.apply(
            quality: quality,
            to: playerOption,
            fallbackUserAgent: PlayerConstants.defaultUserAgent,
            liveReconnectPolicy: .playerManaged
        )
        let plan = applied.plan
        isOnDemand = !plan.isLive
        hasCompanionAudio = plan.audioURL != nil
        recoveryCoordinator.playbackConfigured(isLive: plan.isLive)

        return PlayerTypeResult(
            playerTypes: applied.playerTypes,
            isHLS: plan.isHLS,
            overrideURL: plan.overrideURL,
            overrideTitle: plan.overrideTitle,
            resolvedSelection: plan.resolvedSelection
        )
    }

    @MainActor
    private func assignCurrentPlayURL(
        _ url: URL,
        source: String,
        debugContext: RoomPlaybackDebugContext? = nil
    ) {
        logSelectedStreamBeforePlayback(url, source: source, debugContext: debugContext)
        if currentPlayURL == url {
            #if canImport(KSPlayer)
            if !usesVLCKernel {
                recordAssignedSource()
                // A repeated URL is a reconnect request, not a view identity change.
                // If the surface has not attached yet, its initial prepare uses this URL.
                if let layer = watchedPlayerLayer, layer.url == url {
                    let preferredPlayerType = playerOption.playerTypes.first ?? KSAVPlayer.self
                    if type(of: layer.player) == preferredPlayerType {
                        // replace creates a new media item; reopening the old item immediately
                        // after reset would race its asynchronous close operation.
                        layer.player.replace(url: url, options: playerOption)
                        if let complexLayer = layer as? KSComplexPlayerLayer {
                            layer.player.pipController?.setValue(complexLayer, forKey: "delegate")
                        }
                        layer.prepareToPlay()
                        if playerOption.isAutoPlay {
                            layer.play()
                        }
                    } else {
                        layer.set(url: url, options: playerOption)
                    }
                }
                return
            }
            #endif
            currentPlayURL = nil
            let selectionGeneration = playbackSelectionGeneration
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !self.playbackDiagnosticsEnded,
                      selectionGeneration == self.playbackSelectionGeneration,
                      self.currentPlayURL == nil else { return }
                self.recordAssignedSource()
                self.currentPlayURL = url
            }
            return
        }

        recordAssignedSource()
        currentPlayURL = url
        // token 滚动等 URL 变化:仅更新协调器记录,不重置起播计时/熔断(修 Bug A)。
        recoveryCoordinator.urlChanged(url)
    }

    @MainActor
    private func logSelectedStreamBeforePlayback(
        _ url: URL,
        source: String,
        debugContext: RoomPlaybackDebugContext?
    ) {
        let playerNames = playerOption.playerTypes.map { playerTypeName(for: $0) }
        let selectedPlayers = playerNames.isEmpty ? "未设置" : playerNames.joined(separator: ",")
        let fallbackSelection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs,
            cdnIndex: currentCdnIndex,
            qualityIndex: currentQualityIndex
        )
        let tappedSummary = RoomPlaybackResolver.debugSelectionSummary(
            in: currentRoomPlayArgs,
            selection: debugContext?.tappedSelection
        )
        let effectiveSummary = RoomPlaybackResolver.debugSelectionSummary(
            in: currentRoomPlayArgs,
            selection: debugContext?.effectiveSelection ?? fallbackSelection
        )
        let message = "[PlayerDebug][iOS][WillPlay] source=\(source), platform=\(currentRoom.liveType.rawValue), roomId=\(currentRoom.roomId), tapped=\(tappedSummary), effective=\(effectiveSummary), finalQuality=\(currentPlayQualityString)(qn=\(currentPlayQualityQn)), players=\(selectedPlayers), url=\(url.absoluteString)"
        Logger.debug(message, category: .player)
        BugsnagBootstrap.setLiveContext(platform: currentRoom.liveType.rawValue, roomID: currentRoom.roomId)
        BugsnagBootstrap.setPlayerKernel(selectedPlayers)
    }

    private func playerTypeName(for playerType: MediaPlayerProtocol.Type) -> String {
        let name = String(describing: playerType)
        return name
            .replacingOccurrences(of: "AngelLiveDependencies.", with: "")
            .replacingOccurrences(of: "KSPlayer.", with: "")
    }

    // MARK: - 播放地址设置

    private func applyPlayURL(
        quality: LiveQualityDetail,
        cdn: LiveQualityModel,
        cdnIndex: Int,
        urlIndex: Int,
        debugContext: RoomPlaybackDebugContext,
        diagnosticOperationID: UUID? = nil
    ) {
        if let diagnosticOperationID {
            SupportDiagnosticContext.$operationID.withValue(diagnosticOperationID) {
                applyPlayURL(
                    quality: quality,
                    cdn: cdn,
                    cdnIndex: cdnIndex,
                    urlIndex: urlIndex,
                    debugContext: debugContext
                )
            }
            return
        }
        if RoomPlaybackResolver.shouldRefreshPlaybackOnSelection(quality, currentPlayURL: currentPlayURL) {
            fetchRefreshedPlayURL(
                quality: quality,
                cdn: cdn,
                cdnIndex: cdnIndex,
                urlIndex: urlIndex,
                debugContext: debugContext
            )
            return
        }

        // 通用：直接使用资源侧返回的 URL。
        if let url = RoomPlaybackResolver.playableURL(for: quality) {
            assignCurrentPlayURL(url, source: "direct", debugContext: debugContext)
        }
        isLoading = false
    }

    /// 异步请求新的播放地址（资源声明需要重新取流时使用）
    private func fetchRefreshedPlayURL(
        quality: LiveQualityDetail,
        cdn: LiveQualityModel,
        cdnIndex: Int,
        urlIndex: Int,
        debugContext: RoomPlaybackDebugContext
    ) {
        guard let parsePlatform = SandboxPluginCatalog.platform(for: currentRoom.liveType) else {
            isLoading = false
            return
        }
        qualitySwitchTask?.cancel()
        isLoading = true

        let roomId = currentRoom.roomId
        let selectionGeneration = playbackSelectionGeneration
        qualitySwitchTask = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let preparedQuality = try await RoomPlaybackPreparer.prepare(
                    roomId: roomId,
                    cdn: cdn,
                    quality: quality,
                    plugin: parsePlatform
                )
                try Task.checkCancellation()
                await MainActor.run {
                    guard !Task.isCancelled, !self.playbackDiagnosticsEnded,
                          selectionGeneration == self.playbackSelectionGeneration else { return }
                    self.applyPreparedPlayURL(
                        preparedQuality,
                        cdnIndex: cdnIndex,
                        urlIndex: urlIndex,
                        source: "refreshPlayback",
                        debugContext: debugContext
                    )
                }
            } catch is CancellationError {
                // 任务被取消，不做处理
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, !self.playbackDiagnosticsEnded,
                          selectionGeneration == self.playbackSelectionGeneration else { return }
                    self.applyPreparedPlayURL(
                        quality,
                        cdnIndex: cdnIndex,
                        urlIndex: urlIndex,
                        source: "direct-fallback",
                        debugContext: debugContext
                    )
                }
            }
        }
    }

    @MainActor
    private func applyPreparedPlayURL(
        _ quality: LiveQualityDetail,
        cdnIndex: Int,
        urlIndex: Int,
        source: String,
        debugContext: RoomPlaybackDebugContext
    ) {
        let resolved = resolvePlayerTypes(quality: quality, cdnIndex: cdnIndex, urlIndex: urlIndex)
        let displayTitle = PlaybackDisplay.qualityTitle(quality, in: currentRoomPlayArgs)

        currentPlayQualityString = resolved.overrideTitle ?? displayTitle
        currentPlayQualityQn = quality.qn
        playerOption.playerTypes = resolved.playerTypes
        isHLSStream = resolved.isHLS

        if let resolvedURL = resolved.overrideURL {
            assignCurrentPlayURL(resolvedURL, source: source, debugContext: debugContext)
        } else if let url = RoomPlaybackResolver.playableURL(for: quality) {
            assignCurrentPlayURL(url, source: source, debugContext: debugContext)
        }
        isLoading = false
    }

    @MainActor
    func attachPlayerLayer(_ layer: KSPlayerLayer?) {
        guard !usesVLCKernel else { return }
        watchedPlayerLayer = layer
    }

    #if canImport(KSPlayer)
    @MainActor
    func setPlayerDelegate(playerCoordinator: KSVideoPlayer.Coordinator) {
        playerCoordinator.onStateChanged = { [weak self] layer, state in
            self?.player(layer: layer, state: state)
        }
        playerCoordinator.onFinish = { [weak self] layer, error in
            self?.player(layer: layer, finish: error)
        }
        attachPlayerLayer(playerCoordinator.playerLayer)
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
        // 检查平台是否支持弹幕
        if !platformSupportsDanmu() {
            Task { @MainActor in
                addSystemMessage("当前平台不支持查看弹幕/评论")
            }
            return
        }

        guard danmuConnectionIntent.request() else { return }
        if danmuServerIsConnected == true || danmuServerIsLoading == true {
            return
        }

        danmuConnectionTask?.cancel()
        danmuServerIsLoading = true
        updateDanmakuConnectionStatus(.connecting)
        let room = currentRoom
        danmuConnectionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            var danmakuPlan = LiveParseDanmakuPlan(args: [:], headers: [:])
            do {
                guard let platform = SandboxPluginCatalog.platform(for: room.liveType) else {
                    throw NSError(
                        domain: "danmu.platform",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "未找到平台映射：\(room.liveType.rawValue)"]
                    )
                }
                danmakuPlan = try await LiveParseJSPlatformManager.getDanmakuPlan(
                    platform: platform,
                    roomId: room.roomId,
                    userId: room.userId
                )

                try Task.checkCancellation()
                guard self.currentRoom == room else { return }

                let parameters = danmakuPlan.legacyParameters

                if danmakuPlan.prefersHTTPPolling {
                    // 使用 HTTP 轮询连接
                    self.httpPollingConnection = HTTPPollingDanmakuConnection(
                        parameters: parameters,
                        headers: danmakuPlan.headers,
                        liveType: room.liveType,
                        pluginId: platform.pluginId,
                        roomId: room.roomId,
                        userId: room.userId,
                        danmakuPlan: danmakuPlan
                    )
                    self.httpPollingConnection?.delegate = self
                    self.httpPollingConnection?.connect()
                } else {
                    // 使用 WebSocket 连接
                    self.socketConnection = WebSocketConnection(
                        parameters: parameters,
                        headers: danmakuPlan.headers,
                        liveType: room.liveType,
                        pluginId: platform.pluginId,
                        roomId: room.roomId,
                        userId: room.userId,
                        danmakuPlan: danmakuPlan
                    )
                    self.socketConnection?.delegate = self
                    self.socketConnection?.connect()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.currentRoom == room else { return }
                Logger.error(error, message: "获取弹幕连接失败", category: .danmu)
                self.danmuServerIsLoading = false
                self.updateDanmakuConnectionStatus(
                    .failed,
                    reason: String(localized: "无法获取弹幕连接信息。请检查网络，或重新进入直播间。")
                )
            }
        }
    }

    /// 断开弹幕连接
    @MainActor
    func disconnectSocket(preservingIntent: Bool = false) {
        if !preservingIntent { danmuConnectionIntent.stop() }
        danmuConnectionTask?.cancel()
        danmuConnectionTask = nil
        // 断开 WebSocket
        socketConnection?.delegate = nil
        socketConnection?.disconnect()
        socketConnection = nil

        // 断开 HTTP 轮询
        httpPollingConnection?.delegate = nil
        httpPollingConnection?.disconnect()
        httpPollingConnection = nil

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline.reset()

        danmuServerIsConnected = false
        danmuServerIsLoading = false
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
        suspendDanmakuTranslationForBackground()
        disconnectSocket(preservingIntent: true)
    }

    /// 回到前台时恢复弹幕连接（如果之前连接过）
    @MainActor
    func resumeDanmuUpdatesIfNeeded() {
        playbackDiagnosticsSuspended = false
        resumeDanmakuTranslationAfterBackground()
        guard danmuConnectionIntent.resume() else { return }
        getDanmuInfo()
    }

    @MainActor
    private func suspendDanmakuTranslationForBackground() {
        isDanmakuTranslationSuspended = true
        danmakuTranslationPipeline.reset()
    }

    @MainActor
    private func resumeDanmakuTranslationAfterBackground() {
        isDanmakuTranslationSuspended = false
    }

    /// 刷新当前播放流
    @MainActor
    func refreshPlayback() {
        Task {
            await loadPlayURL(force: true)
        }
    }

    @MainActor
    func updateAutoPictureInPicture() {
        #if canImport(KSPlayer)
        guard let layer = watchedPlayerLayer as? KSComplexPlayerLayer else { return }
        let ownsPictureInPicture = playbackSurfaceID.map {
            PlaybackSessionRegistry.shared.isOwner($0, of: .pictureInPicture)
        } ?? false
        KSPlayerInlinePictureInPicture.update(
            PlayerSettingModel().enableAutoPiPOnBackground && ownsPictureInPicture,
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
    
    /// 统一的消息追加方法，自动管理消息数量
    /// 优化：在追加前检查容量，避免数组频繁扩容和移除操作
    @MainActor
    private func appendDanmuMessage(_ message: ChatMessage) {
        // 如果已满，先移除最旧的消息
        if danmuMessages.count >= PlayerConstants.maxDanmuMessageCount {
            danmuMessages.removeFirst()
        }
        danmuMessages.append(message)
    }
}

// MARK: - WebSocketConnectionDelegate
extension RoomInfoViewModel: WebSocketConnectionDelegate {
    func webSocketDidConnect() {
        danmuServerIsConnected = true
        danmuServerIsLoading = false
        updateDanmakuConnectionStatus(.connected)
        Logger.info("弹幕服务已连接", category: .danmu)
    }

    func webSocketDidDisconnect(error: Error?) {
        danmuServerIsConnected = false
        danmuServerIsLoading = false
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
        danmuServerIsLoading = true
        // The same reconnect cycle keeps its status or issue until a new event arrives.
        guard attempt == 1 else { return }
        updateDanmakuConnectionStatus(
            .reconnecting,
            reason: danmakuFailureReason ?? String(localized: "正在尝试恢复弹幕连接。")
        )
    }

    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        // 屏蔽词作用于 text:图片弹幕的 text 是降级文案,语义与纯文本弹幕一致
        let originalText = message.text
        guard !danmuSettings.shouldBlockDanmu(originalText) else { return }
        if isDanmakuTranslationSuspended {
            deliverDanmakuMessage(message)
            return
        }
        danmakuTranslationPipeline.enqueue(message, onNativeTranslationFailure: { [weak self] _ in
            self?.addSystemMessage("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
        }) { [weak self] translatedMessage in
            guard let self,
                  !self.danmuSettings.shouldBlockDanmu(originalText)
            else { return }
            self.deliverDanmakuMessage(translatedMessage)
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

// MARK: - KSPlayerLayerDelegate
extension RoomInfoViewModel: KSPlayerLayerDelegate {
    func player(layer: KSPlayer.KSPlayerLayer, state: KSPlayer.KSPlayerState) {
        playbackDiagnostics.engineStateChanged(mapKSPlayerEngineState(state), isPlaying: layer.player.isPlaying)
        attachPlayerLayer(layer)
        isPlaying = layer.player.isPlaying
        let engine = mapEngineState(state)
        engineState = engine
        // 状态变化喂给协调器:起播成功/抖动/终态的判定与熔断预算全在状态机内。
        recoveryCoordinator.stateChanged(engine)

        guard state == .readyToPlay else { return }
        updateAutoPictureInPicture()

        // 播放器就绪后重设一次系统媒体中心(Now Playing)信息。
        // NowPlayingManager.update 是媒体中心内容的唯一来源(房间标题/主播/平台/封面);
        // 而 KSComplexPlayerLayer 只会清空它:set(resource) 置 nil(VideoPlayerView:80)、
        // .initialized 置 nil(KSPlayerLayer:656)。这些清空与 DetailPlayerView.onAppear 里同步执行的
        // update 抢同一个全局字典,而清空多发生在异步起播链路(loadPlayURL→resource→init)之后,
        // 会把 onAppear 写的信息抹掉 → 媒体中心有概率变空。
        // readyToPlay 是所有清空动作之后的稳定时点(此后至下次重建不再清空),在此补写一次即可确保
        // 我们的信息最后落地;恢复协调器每次重建也会重新走到 readyToPlay,自动补回被清空的信息。
        if let playbackSurfaceID {
            NowPlayingManager.update(
                room: currentRoom,
                isPlaying: layer.player.isPlaying,
                surfaceID: playbackSurfaceID
            )
        }
    }

    func player(layer: KSPlayer.KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        // 播放进度回调
    }

    func player(layer: KSPlayer.KSPlayerLayer, finish error: Error?) {
        guard layer.url == currentPlayURL, !playbackDiagnosticsEnded else { return }
        // 直播 EOF 交给协调器恢复；点播正常结束不重取播放地址。
        guard let error else {
            if recoveryCoordinator.isLive {
                Logger.warning("[Playback] 直播流结束，交给恢复协调器处理", category: .player)
            } else {
                Logger.info("[Playback] 点播正常结束", category: .player)
            }
            recoveryCoordinator.finished(error: nil)
            return
        }
        let errorMsg = error.localizedDescription
        // KSPlayer 内部重连最终失败后，可重试错误交给协调器做整会话阶梯重建。
        if isRetryablePlaybackError(errorMsg) {
            Logger.warning("========== 🔴 [EOF-RECOVER] 播放中断(可重试)→ 无感续签重取地址续播 · reason=\(errorMsg) ==========", category: .player)
            recoveryCoordinator.finished(error: error)
            return
        }
        Logger.error("[KSPlayer] non-retryable playback error on iOS: \(errorMsg)", category: .player)
        checkLiveStatusOnError(error: error)
    }

    func player(layer: KSPlayer.KSPlayerLayer, bufferedCount: Int, consumeTime: TimeInterval) {
        // 缓冲回调
    }

    // MARK: - 受控播放重建

    private func isRetryablePlaybackError(_ message: String) -> Bool {
        message.contains("avformat can't open input")
            || message.contains("timed out")
            || message.contains("Operation timed out")
            || message.contains("End of file")
            || message.contains("readFrame")
            || message.contains("I/O error")
    }

    /// 播放器错误时检查直播状态
    @MainActor
    func checkLiveStatusOnError(error: Error) {
        // 恢复阶梯未结束时不进错误页,避免无感续播被打断
        if isPlaybackRecovering { return }
        let room = currentRoom
        let selectionGeneration = playbackSelectionGeneration
        Task {
            do {
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId,
                    userId: room.userId,
                    liveType: room.liveType
                )
                guard selectionGeneration == playbackSelectionGeneration, !playbackDiagnosticsEnded else { return }
                if state == .close || state == .unknow {
                    // 主播已下播
                    displayState = .streamerOffline
                } else {
                    // 仍在直播但连接失败，显示错误
                    playError = error
                    playErrorMessage = error.localizedDescription
                    displayState = .error
                }
            } catch let statusError where statusError.isNotLive {
                guard selectionGeneration == playbackSelectionGeneration, !playbackDiagnosticsEnded else { return }
                // 插件明确返回 NOT_LIVE，按已下播处理
                displayState = .streamerOffline
            } catch {
                guard selectionGeneration == playbackSelectionGeneration, !playbackDiagnosticsEnded else { return }
                // 检查状态失败，显示原始错误
                playError = error
                playErrorMessage = error.localizedDescription
                displayState = .error
            }
        }
    }

    /// 选择下一条可用 CDN。仅有 1 条时返回 nil,让上层走 refresh 分支。
    func nextCdnIndex() -> Int? {
        guard let args = currentRoomPlayArgs, args.count > 1 else { return nil }
        return (currentCdnIndex + 1) % args.count
    }

}

// MARK: - PlaybackRecoveryHost
// watchedPlayerLayer / currentCdnIndex / currentQualityIndex / changePlayUrl /
// refreshPlayback / nextCdnIndex / checkLiveStatusOnError 均已具备,直接 conform。
extension RoomInfoViewModel: PlaybackRecoveryHost {}
