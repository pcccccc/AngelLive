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

/// 播放器显示状态
enum PlayerDisplayState {
    case loading
    case playing
    case error
    case streamerOffline  // 主播已下播
}

@Observable
final class RoomInfoViewModel {
    let subtitlePlayback = LiveSubtitlePlaybackState()

    var appViewModel: AppState

    var roomList: [LiveModel] = []
    var currentRoom: LiveModel
    var currentRoomIsLiked = false
    var currentRoomLikeLoading = false

    var playerOption: PlayerOptions
    var currentRoomPlayArgs: [LiveQualityModel]?
    var currentPlayURL: URL?
    var currentPlayQualityString = "清晰度"
    var currentPlayQualityQn = 0
    var currentCdnIndex = 0      // 当前选中的线路索引
    var currentQualityIndex = 0  // 当前选中的清晰度索引
    var fullUIQualityTitle: String {
        guard let selection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs, cdnIndex: currentCdnIndex, qualityIndex: currentQualityIndex
        ) else { return String(localized: "清晰度") }
        return PlaybackDisplay.qualityTitle(selection.quality, in: currentRoomPlayArgs)
    }
    var showControlView: Bool = true
    var isPlaying = false
    private(set) var isOnDemand = false
    var userPaused = false  // 跟踪用户是否手动暂停
    weak var playerCoordinator: KSVideoPlayer.Coordinator?
    private var playArgsTask: Task<Void, Never>?
    private var qualitySwitchTask: Task<Void, Never>?

    // MARK: - 统一播放恢复协调器
    /// 卡顿检测 + 自动恢复的单一状态机,替换原 stall watchdog + managed retry(与 iOS/macOS 共用一份)。
    /// 状态机本体在 AngelLiveCore(可单测);胶水(采样/动作映射)在 AngelLiveDependencies。
    /// 当前监视的 playerLayer,供 sample provider 读取 KSPlayer dynamicInfo。
    var watchedPlayerLayer: KSPlayerLayer? {
        guard !playbackDiagnosticsEnded, let layer = playerCoordinator?.playerLayer, layer.url == currentPlayURL else { return nil }
        #if canImport(KSPlayer)
        if usesFullUI, !livePlayerCallbacks.isBound(to: layer) { return nil }
        #endif
        return layer
    }
    #if canImport(KSPlayer)
    @ObservationIgnored private let livePlayerCallbacks = LiveKSPlayerCallbacks()
    #endif
    @ObservationIgnored private var _recoveryCoordinator: PlaybackRecoveryCoordinator?
    private var _playbackDiagnostics: PlaybackDiagnosticsSession?
    @ObservationIgnored private var pendingPlayerFinish: (layer: KSPlayerLayer, player: AnyObject, error: Error?)?
    @ObservationIgnored private var pendingReopenURL: URL?
    @ObservationIgnored private var statusCheckTask: Task<Void, Never>?
    @ObservationIgnored private var playbackSelectionGeneration = UUID()
    @ObservationIgnored private var playbackRequestGeneration = UUID()
    @ObservationIgnored private var playbackDiagnosticsEnded = false
    @ObservationIgnored private var playbackDiagnosticsSuspended = false
    @ObservationIgnored private var hasSelectedInitialPlayback = false

    @MainActor
    var playbackDiagnostics: PlaybackDiagnosticsSession {
        if let session = _playbackDiagnostics { return session }
        let session = PlaybackDiagnosticsSession()
        _playbackDiagnostics = session
        return session
    }

    @MainActor var startupStage: PlaybackStartupStage { playbackDiagnostics.startupStage }
    @MainActor var recoveryNotice: PlaybackRecoveryNotice? { playbackDiagnostics.recoveryNotice }
    @MainActor var hasObservedPlaybackProgress: Bool {
        usesFullUI ? playbackDiagnostics.hasCurrentSourceProgress : playbackDiagnostics.hasStartedPlayback
    }

    @MainActor
    private var callbackFence: PlaybackCallbackFence {
        PlaybackCallbackFence(room: currentRoom, requestGeneration: playbackRequestGeneration,
                              selectionGeneration: playbackSelectionGeneration)
    }

    @MainActor
    private func accepts(_ fence: PlaybackCallbackFence) -> Bool {
        fence.accepts(current: callbackFence, ended: playbackDiagnosticsEnded, cancelled: Task.isCancelled)
    }

    @MainActor
    private func cancelPlaybackRequests() {
        playArgsTask?.cancel()
        playArgsTask = nil
        qualitySwitchTask?.cancel()
        qualitySwitchTask = nil
        statusCheckTask?.cancel()
        statusCheckTask = nil
    }

    @MainActor
    func interruptPlaybackDiagnostics() {
        playbackDiagnosticsSuspended = true
        _playbackDiagnostics?.interruptStartup()
    }

    @MainActor
    func endPlaybackDiagnostics() {
        playbackDiagnosticsEnded = true
        #if canImport(KSPlayer)
        livePlayerCallbacks.unbind()
        livePlayerCallbacks.onPlaybackTime = nil
        #endif
        _recoveryCoordinator?.stop()
        pendingReopenURL = nil
        pendingPlayerFinish = nil
        cancelPlaybackRequests()
        disConnectSocket()
        stopRoomTimers()
        playbackSelectionGeneration = UUID()
        playbackRequestGeneration = UUID()
        _playbackDiagnostics?.end()
    }

    isolated deinit {
        stopRoomTimers()
    }

    /// Finish a committed same-URL reopen before a new request takes ownership of the source.
    @MainActor
    private func completePendingReopen() {
        guard let url = pendingReopenURL else { return }
        pendingReopenURL = nil
        recordAssignedSource()
        currentPlayURL = url
        recoveryCoordinator.urlChanged(url)
    }

    @MainActor
    private func recordAssignedSource() {
        pendingPlayerFinish = nil
        guard !playbackDiagnosticsEnded,
              let args = currentRoomPlayArgs, args.indices.contains(currentCdnIndex) else { return }
        #if canImport(KSPlayer)
        if usesFullUI { livePlayerCallbacks.diagnostics = playbackDiagnostics }
        #endif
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
        // tvOS:起播 12s。stall 监控开启(KSAVPlayer 路径由采样源内部豁免 → 返回 nil)。
        PlaybackRecoveryFactory.make(host: self, config: .desktopTV(stallMonitoringEnabled: true),
                                     diagnostics: playbackDiagnostics, observesMediaCallbacks: usesFullUI)
    }

    var isLoading = false
    var rotationAngle = 0.0
    var hasError = false
    var errorMessage = ""
    var currentError: Error? = nil
    var displayState: PlayerDisplayState = .loading  // 播放器显示状态
    /// 画质面板点击「登录后可用」档位后，请求外层播放页弹出登录（登录协议 v1 authLimit）
    var pendingLoginRequest: AuthenticationRecoveryRequest?

    var dynamicInfo: DynamicInfo?
    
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
    var showControl = false {
        didSet {
            if showControl && !usesFullUI {
                controlViewOptionSecond = 5  // 重置计时器
            }
        }
    }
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
    /// 是否经历过断开(用于区分"首次连上"与"重连恢复",避免正常进房弹气泡)
    private var danmuHadDisconnected = false
    /// 每次观看最多显示三次断开/重连提示；自动重连和手动重试不重置额度。
    private var danmuFailureHintCount = 0
    var supportsDanmu: Bool {
        isTVUIAuditFixture || PlatformCapability.supports(.danmaku, for: currentRoom.liveType)
    }

#if DEBUG
    @ObservationIgnored private(set) var isTVUIAuditFixture = false
#else
    var isTVUIAuditFixture: Bool { false }
#endif

    private var usesFullUI: Bool { isTVUIAuditFixture || appViewModel.pluginAvailability.hasAvailablePlugins }

#if DEBUG
    @ObservationIgnored private(set) var tvUIAuditSettings: TVUIAuditSettings?

    @MainActor
    init(tvUIAuditRoom room: LiveModel, appViewModel: AppState, playArgs: [LiveQualityModel], localVideo: URL? = nil) {
        self.currentRoom = room
        self.appViewModel = appViewModel
        self.roomType = .live
        self.playerOption = PlayerOptions()
        self.danmakuTranslationPipeline = nil
        self.isTVUIAuditFixture = true
        self.currentRoomPlayArgs = playArgs
        if let localVideo {
            // The live UI observes real playhead samples. Fixture startup times are never persisted.
            _playbackDiagnostics = PlaybackDiagnosticsSession(isLoggingEnabled: { false }, finishStartup: { _ in })
            playbackDiagnostics.sourceAssigned(pluginID: room.liveType.rawValue, lineID: "source-a", line: 0, quality: 0)
            recoveryCoordinator.playbackConfigured(isLive: false)
            playerOption.registerRemoteControll = false
            #if canImport(KSPlayer)
            playerOption.isLoopPlay = true
            #endif
            currentPlayURL = localVideo
            return
        }
        self.tvUIAuditSettings = TVUIAuditSettings()
        self.userPaused = true
        self.isPlaying = true
        self.displayState = .playing
        subtitlePlayback.startAutomatically(activationID: subtitlePlayback.activationID)
        changePlayUrl(cdnIndex: 0, urlIndex: 0, selectionOrigin: .automatic)
    }

    @MainActor
    private func selectTVUIAuditQuality(cdnIndex: Int, qualityIndex: Int) {
        guard let selection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs, cdnIndex: cdnIndex, qualityIndex: qualityIndex
        ) else { return }
        currentCdnIndex = cdnIndex
        currentQualityIndex = qualityIndex
        currentPlayQualityQn = selection.quality.qn
        currentPlayQualityString = selection.quality.title
        currentPlayURL = URL(string: selection.quality.url)
    }
#endif
    
    @MainActor
    init(currentRoom: LiveModel, appViewModel: AppState, enterFromLive: Bool, roomType: LiveRoomListType) {
        KSOptions.isAutoPlay = true
        KSOptions.isSecondOpen = true
        let option = PlayerOptions()
        option.userAgent = "libmpv"
        option.registerRemoteControll = false
        option.syncSystemRate = SettingStore().syncSystemRate
        self.playerOption = option
        self.currentRoom = currentRoom
        self.appViewModel = appViewModel
        self.currentRoomIsLiked = appViewModel.pluginAvailability.hasAvailablePlugins
            ? appViewModel.favoriteViewModel.isFavorited(room: currentRoom)
            : appViewModel.favoriteViewModel.roomList.contains { $0.roomId == currentRoom.roomId }
        self.roomType = roomType
        self.danmakuTranslationPipeline = DanmakuTranslationPipeline()
        getPlayArgs()
    }
    
    /**
     切换清晰度
    */
    enum PlaybackQualitySelectionResult: Equatable {
        case accepted
        case loginRecovery
        case unchanged
    }

    @MainActor
    func selectPlaybackQuality(cdnIndex: Int, urlIndex: Int) -> PlaybackQualitySelectionResult {
        guard let selection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs,
            cdnIndex: cdnIndex,
            qualityIndex: urlIndex
        ) else { return .unchanged }
        guard let action = RoomPlaybackResolver.lockAction(for: selection.quality) else {
            changePlayUrl(cdnIndex: cdnIndex, urlIndex: urlIndex, selectionOrigin: .user)
            return .accepted
        }
        switch action {
        case .requestLogin(let message):
            #if DEBUG
            if isTVUIAuditFixture {
                pendingLoginRequest = AuthenticationRecoveryRequest(pluginIDs: TVUIAuditFixtures.loginPluginIDs)
                return .loginRecovery
            }
            #endif
            if let pluginId = SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId {
                pendingLoginRequest = AuthenticationRecoveryRequest(pluginIDs: [pluginId])
                return .loginRecovery
            }
            showToast(false, title: message)
        case .showMessage(let message):
            showToast(false, title: message)
        }
        return .unchanged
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
    private func changePlayUrl(
        cdnIndex: Int,
        urlIndex: Int,
        selectionOrigin: PlaybackSelectionOrigin,
        reportRefreshFailure: Bool = false
    ) {
#if DEBUG
        if isTVUIAuditFixture {
            selectTVUIAuditQuality(cdnIndex: cdnIndex, qualityIndex: urlIndex)
            return
        }
#endif
        guard !playbackDiagnosticsEnded else { return }
        guard let playArgs = currentRoomPlayArgs, !playArgs.isEmpty,
              playArgs.indices.contains(cdnIndex) else {
            isLoading = false
            return
        }

        let currentCdn = playArgs[cdnIndex]
        guard currentCdn.qualitys.indices.contains(urlIndex) else { return }
        completePendingReopen()
        cancelPlaybackRequests()
        playbackSelectionGeneration = UUID()
        renewLiveStatusPolling()
        playbackDiagnostics.interruptStartup()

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

        // 逻辑会话 = 本次进房(roomId)。同 key 时协调器内部早退,自身的 switchCDN/refresh
        // 不会重置熔断预算;仅首次进房真正复位。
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
            currentPlayQualityString = currentQuality.title
            currentPlayQualityQn = currentQuality.qn
            self.currentCdnIndex = cdnIndex
            self.currentQualityIndex = urlIndex

            // 在 applyPlayURL 之前先决定播放内核，避免首次起播沿用 PlayerOptions 默认 [KSAVPlayer]
            // 导致 FLV 流被 AVPlayer 收到后报 AVError -11850(serverIncorrectlyConfigured) 卡住。
            let resolved = resolvePlayerTypes(quality: currentQuality, cdnIndex: cdnIndex, urlIndex: urlIndex)
            applyResolvedPlayerTypes(resolved.playerTypes)
            recordAutomaticPlaybackConfiguration(
                cdn: currentCdn,
                quality: currentQuality,
                cdnIndex: cdnIndex,
                qualityIndex: urlIndex
            )

            applyPlayURL(
                quality: currentQuality,
                cdn: currentCdn,
                debugContext: debugContext,
                reportRefreshFailure: reportRefreshFailure,
                diagnosticOperationID: selectionOperationID
            )
            return
        }

        let resolved = resolvePlayerTypes(quality: currentQuality, cdnIndex: cdnIndex, urlIndex: urlIndex)
        let effectiveSelection = resolved.resolvedSelection ?? tappedSelection
        let effectiveQuality = effectiveSelection?.quality ?? currentQuality
        let debugContext = RoomPlaybackDebugContext(
            tappedSelection: tappedSelection,
            effectiveSelection: effectiveSelection
        )

        currentPlayQualityString = effectiveQuality.title
        currentPlayQualityQn = effectiveQuality.qn
        self.currentCdnIndex = effectiveSelection?.cdnIndex ?? cdnIndex
        self.currentQualityIndex = effectiveSelection?.qualityIndex ?? urlIndex

        applyResolvedPlayerTypes(resolved.playerTypes)
        let effectiveCdn = effectiveSelection.map { playArgs[$0.cdnIndex] } ?? currentCdn
        recordAutomaticPlaybackConfiguration(
            cdn: effectiveCdn,
            quality: effectiveQuality,
            cdnIndex: self.currentCdnIndex,
            qualityIndex: self.currentQualityIndex
        )

        if let resolvedURL = resolved.overrideURL {
            setPlayURL(resolvedURL, source: "resolved", debugContext: debugContext)
            currentPlayQualityString = resolved.overrideTitle ?? effectiveQuality.title
            isLoading = false
            return
        }

        applyPlayURL(
            quality: effectiveQuality,
            cdn: effectiveCdn,
            debugContext: debugContext,
            reportRefreshFailure: reportRefreshFailure,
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

    private struct PlayerTypeResult {
        let playerTypes: [MediaPlayerProtocol.Type]
        let overrideURL: URL?
        let overrideTitle: String?
        let resolvedSelection: RoomPlaybackSelection?
    }

    @MainActor
    private func resolvePlayerTypes(quality: LiveQualityDetail, cdnIndex: Int, urlIndex: Int) -> PlayerTypeResult {
        let applied = KSPlayerSessionConfigurator.apply(
            quality: quality,
            to: playerOption,
            fallbackUserAgent: "libmpv",
            liveReconnectPolicy: .playerManaged
        )
        let plan = applied.plan
        isOnDemand = usesFullUI && !plan.isLive
        recoveryCoordinator.playbackConfigured(isLive: plan.isLive)

        return PlayerTypeResult(
            playerTypes: applied.playerTypes,
            overrideURL: plan.overrideURL,
            overrideTitle: plan.overrideTitle,
            resolvedSelection: plan.resolvedSelection
        )
    }

    @MainActor
    private func applyResolvedPlayerTypes(_ playerTypes: [MediaPlayerProtocol.Type]) {
        guard let first = playerTypes.first else { return }
        let second = playerTypes.dropFirst().first
        applyPlayerTypes(first: first, second: second)
    }

    @MainActor
    private func setPlayURL(
        _ url: URL,
        source: String,
        debugContext: RoomPlaybackDebugContext? = nil
    ) {
        logSelectedStreamBeforePlayback(url, source: source, debugContext: debugContext)
        #if canImport(KSPlayer)
        if usesFullUI, let layer = playerCoordinator?.playerLayer, layer.url == url {
            recordAssignedSource()
            currentPlayURL = url
            livePlayerCallbacks.reopen(layer, url: url, options: playerOption)
            recoveryCoordinator.urlChanged(url)
            return
        }
        #endif
        if currentPlayURL == url {
            pendingReopenURL = url
            currentPlayURL = nil
            let fence = callbackFence
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.accepts(fence) else { return }
                self.completePendingReopen()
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
        let tappedSummary = RoomPlaybackResolver.debugSelectionSummary(
            in: currentRoomPlayArgs,
            selection: debugContext?.tappedSelection
        )
        let effectiveSummary = RoomPlaybackResolver.debugSelectionSummary(
            in: currentRoomPlayArgs,
            selection: debugContext?.effectiveSelection
        )
        let message = "[PlayerDebug][tvOS][WillPlay] source=\(source), platform=\(currentRoom.liveType.rawValue), roomId=\(currentRoom.roomId), tapped=\(tappedSummary), effective=\(effectiveSummary), finalQuality=\(currentPlayQualityString)(qn=\(currentPlayQualityQn)), players=\(selectedPlayers), url=\(url.absoluteString)"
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

    @MainActor
    private func applyPlayURL(
        quality: LiveQualityDetail,
        cdn: LiveQualityModel,
        debugContext: RoomPlaybackDebugContext,
        reportRefreshFailure: Bool,
        diagnosticOperationID: UUID? = nil
    ) {
        if let diagnosticOperationID {
            SupportDiagnosticContext.$operationID.withValue(diagnosticOperationID) {
                applyPlayURL(quality: quality, cdn: cdn, debugContext: debugContext,
                             reportRefreshFailure: reportRefreshFailure)
            }
            return
        }
        if RoomPlaybackResolver.shouldRefreshPlaybackOnSelection(quality, currentPlayURL: currentPlayURL) {
            fetchRefreshedPlayURL(
                quality: quality,
                cdn: cdn,
                cdnIndex: currentCdnIndex,
                urlIndex: currentQualityIndex,
                debugContext: debugContext,
                reportRefreshFailure: reportRefreshFailure
            )
            return
        }

        if let url = RoomPlaybackResolver.playableURL(for: quality) {
            setPlayURL(url, source: "direct", debugContext: debugContext)
        } else if reportRefreshFailure {
            reportUnavailableRefreshSource()
        }
        isLoading = false
    }

    private func fetchRefreshedPlayURL(
        quality: LiveQualityDetail,
        cdn: LiveQualityModel,
        cdnIndex: Int,
        urlIndex: Int,
        debugContext: RoomPlaybackDebugContext,
        reportRefreshFailure: Bool
    ) {
        guard let parsePlatform = SandboxPluginCatalog.platform(for: currentRoom.liveType) else {
            if reportRefreshFailure { reportUnavailableRefreshSource() }
            isLoading = false
            return
        }
        isLoading = true

        let fence = callbackFence
        qualitySwitchTask = Task { @MainActor [weak self] in
            guard let self, self.accepts(fence) else { return }
            let resolvedQuality: LiveQualityDetail
            let source: String
            do {
                resolvedQuality = try await RoomPlaybackPreparer.prepare(
                    roomId: fence.room.roomId, cdn: cdn, quality: quality, plugin: parsePlatform
                )
                source = "refreshPlayback"
            } catch is CancellationError {
                if self.accepts(fence) {
                    self.qualitySwitchTask = nil
                    self.isLoading = false
                    self.deliverPendingPlayerFinish()
                }
                return
            } catch {
                resolvedQuality = quality
                source = "direct-fallback"
            }
            guard self.accepts(fence) else { return }
            self.qualitySwitchTask = nil
            self.applyPreparedPlayURL(resolvedQuality, cdnIndex: cdnIndex, urlIndex: urlIndex,
                                      source: source, debugContext: debugContext,
                                      reportRefreshFailure: reportRefreshFailure)
            self.deliverPendingPlayerFinish()
        }
    }

    @MainActor
    private func applyPreparedPlayURL(
        _ quality: LiveQualityDetail,
        cdnIndex: Int,
        urlIndex: Int,
        source: String,
        debugContext: RoomPlaybackDebugContext,
        reportRefreshFailure: Bool
    ) {
        let resolved = resolvePlayerTypes(quality: quality, cdnIndex: cdnIndex, urlIndex: urlIndex)

        currentPlayQualityString = resolved.overrideTitle ?? quality.title
        currentPlayQualityQn = quality.qn
        applyResolvedPlayerTypes(resolved.playerTypes)

        if let resolvedURL = resolved.overrideURL {
            setPlayURL(resolvedURL, source: source, debugContext: debugContext)
        } else if let url = RoomPlaybackResolver.playableURL(for: quality) {
            setPlayURL(url, source: source, debugContext: debugContext)
        } else if reportRefreshFailure {
            reportUnavailableRefreshSource()
        }
        isLoading = false
    }

    @MainActor
    private func reportUnavailableRefreshSource() {
        playbackDiagnostics.sourceUnavailable()
        showToast(false, title: "刷新失败，暂无可用播放地址")
    }
    
    /// 恢复协调器是否正在自动续播(重新取参/切源)。用于静默刷新,避免全屏错误页打断。
    @MainActor
    private var isPlaybackRecovering: Bool {
        if case .recovering = _recoveryCoordinator?.phase { return true }
        return false
    }

    /**
     获取播放参数。
     
     - Parameters:
       - silent: 已在播时的续播重取;不全屏 loading/错误页抢 UI。
    */
    @MainActor
    func getPlayArgs(silent: Bool = false, diagnosticAction: SupportDiagnosticAction = .openedRoom,
                     reportRefreshFailure: Bool = false) {
        guard !isTVUIAuditFixture else { return }
        guard !playbackDiagnosticsEnded else { return }
        completePendingReopen()
        cancelPlaybackRequests()
        playbackRequestGeneration = UUID()
        renewLiveStatusPolling()
        let fence = callbackFence
        playbackDiagnostics.fetchingSource()
        if !silent {
            if usesFullUI {
                hasError = false
                currentError = nil
                errorMessage = ""
                displayState = .loading
            }
            isLoading = true
        }
        playArgsTask = Task {
            guard accepts(fence) else { return }
            defer {
                if accepts(fence) {
                    playArgsTask = nil
                    deliverPendingPlayerFinish()
                }
            }
            let room = fence.room
            do {
                guard let platform = SandboxPluginCatalog.platform(for: room.liveType) else {
                    throw LiveParseError.liveParseError("不支持的平台", "\(currentRoom.liveType)")
                }
                let operationID = SupportDiagnosticsService.shared.recordAction(
                    diagnosticAction,
                    context: SupportDiagnosticActionContext.room(
                        room,
                        additional: ["silentRefresh": String(silent)]
                    )
                )
                try await SupportDiagnosticContext.$operationID.withValue(operationID) {
                    let playArgs = try await LiveParseJSPlatformManager.getPlayArgs(
                        platform: platform,
                        roomId: room.roomId,
                        userId: room.userId
                    )
                    await self.updateCurrentRoomPlayArgs(playArgs, fence: fence,
                                                         reportRefreshFailure: reportRefreshFailure)
                }
            } catch is CancellationError {
                if accepts(fence) { isLoading = false }
            } catch {
                guard accepts(fence) else { return }
                playbackDiagnostics.sourceUnavailable()
                isLoading = false
                // 恢复过程中取参失败:交给协调器继续阶梯,不立刻进错误页
                if silent || isPlaybackRecovering {
                    if reportRefreshFailure { showToast(false, title: "刷新失败，请稍后重试") }
                    return
                }
                // 插件明确返回 NOT_LIVE：显示已下播状态，而不是错误页
                if error.isNotLive {
                    displayState = .streamerOffline
                    return
                }
                hasError = true
                currentError = error
                errorMessage = error.localizedDescription
            }
        }
    }
    
    @MainActor
    private func updateCurrentRoomPlayArgs(
        _ playArgs: [LiveQualityModel], fence: PlaybackCallbackFence, reportRefreshFailure: Bool
    ) async {
        guard accepts(fence) else { return }
        var preferredIndex = currentCdnIndex
        if !hasSelectedInitialPlayback {
            let pluginID = SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId ?? currentRoom.liveType.rawValue
            if let learned = await CDNPreferenceStore.shared.preferredIndex(in: playArgs, pluginID: pluginID) {
                preferredIndex = learned
            }
            guard accepts(fence) else { return }
            if preferredIndex != currentCdnIndex {
                playbackDiagnostics.preferenceApplied(originalIndex: currentCdnIndex, chosenIndex: preferredIndex)
            }
        }
        if playArgs.isEmpty {
            if reportRefreshFailure {
                reportUnavailableRefreshSource()
                isLoading = false
                return
            }
            self.currentRoomPlayArgs = playArgs
            playbackDiagnostics.sourceUnavailable()
            self.isLoading = false
            if !isPlaybackRecovering {
                showToast(false, title: "获取直播间信息失败")
            }
            return
        }

        // 重新取参后尽量保持当前线路/清晰度,避免无感续播跳回默认档
        let firstLoad = currentPlayURL == nil
        // 自动选择跳过插件标记为登录/会员才能看的档位（全部被锁时保持原逻辑）
        let clamped = if !hasSelectedInitialPlayback && appViewModel.pluginAvailability.hasAvailablePlugins {
            RoomPlaybackResolver.initialSelection(
                in: playArgs,
                preferredCdnIndex: preferredIndex,
                preference: appViewModel.playerSettingsViewModel.defaultPlaybackQuality
            )
        } else {
            RoomPlaybackResolver.automaticSelection(
                in: playArgs,
                preferredCdnIndex: preferredIndex,
                preferredQualityIndex: currentQualityIndex
            )
        }
        if reportRefreshFailure, RoomPlaybackResolver.selection(
            in: playArgs, cdnIndex: clamped.cdnIndex, qualityIndex: clamped.qualityIndex
        ) == nil {
            reportUnavailableRefreshSource()
            isLoading = false
            return
        }
        self.currentRoomPlayArgs = playArgs
        // Source resolution has committed. Selecting its quality must not cancel its own task.
        playArgsTask = nil
        self.changePlayUrl(
            cdnIndex: clamped.cdnIndex,
            urlIndex: clamped.qualityIndex,
            selectionOrigin: .automatic,
            reportRefreshFailure: reportRefreshFailure
        )
        hasSelectedInitialPlayback = true

        // 开一个定时，检查主播是否已经下播(仅首次装表,避免续播重复挂 timer)
        if firstLoad, liveFlagTimer == nil,
           appViewModel.playerSettingsViewModel.openExitPlayerViewWhenLiveEnd,
           PlatformHostBehavior.supportsLiveEndPolling(for: currentRoom.liveType) {
            let interval = TimeInterval(appViewModel.playerSettingsViewModel.openExitPlayerViewWhenLiveEndSecond)
            liveFlagTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { self.liveStatusPollingSession?.poll() }
            }
            renewLiveStatusPolling()
        }

        // 仅首次进房拉弹幕;续播重取参数不重连弹幕
        if firstLoad, appViewModel.danmuSettingsViewModel.showDanmu {
            getDanmuInfo()
        }
    }
    
    @MainActor func setPlayerDelegate(playerCoordinator: KSVideoPlayer.Coordinator) {
        guard !playbackDiagnosticsEnded else { return }
        self.playerCoordinator = playerCoordinator
        #if canImport(KSPlayer)
        if usesFullUI {
            if let layer = playerCoordinator.playerLayer { livePlayerCallbacks.bind(to: layer) }
            livePlayerCallbacks.onPlaybackTime = { [weak self] layer, time, total in
                self?.player(layer: layer, currentTime: time, totalTime: total)
            }
        }
        #endif
        // Keep the Coordinator as KSPlayerLayerDelegate so its published state,
        // time model, and tvOS controls continue receiving every engine event.
        playerCoordinator.onStateChanged = { [weak self] layer, state in
            self?.player(layer: layer, state: state)
        }
        playerCoordinator.onFinish = { [weak self] layer, error in
            self?.player(layer: layer, finish: error)
        }
    }

    @MainActor func togglePlayPause() {
        if userPaused {
            playerCoordinator?.playerLayer?.play()
            userPaused = false
        } else {
            playerCoordinator?.playerLayer?.pause()
            userPaused = true
        }
    }

    @MainActor
    private func applyPlayerTypes(first: MediaPlayerProtocol.Type, second: MediaPlayerProtocol.Type?) {
        if let second {
            playerOption.playerTypes = [first, second]
        } else {
            playerOption.playerTypes = [first]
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
                guard let self, self.usesFullUI else { return }
                updateFullUIDanmakuStatus(nil)
            }
        ) { [weak self] _ in
            guard let self else { return }
            if usesFullUI { updateFullUIDanmakuStatus(.failed) }
        }
        if case .started = result, usesFullUI { updateFullUIDanmakuStatus(.connecting) }
    }
    
    func disConnectSocket() {
        danmakuSession.disconnect()

        // §6.2 清空去突发缓冲,避免陈旧弹幕在切房/断流后继续飞出
        danmuShootScheduler.reset()
        danmakuTranslationPipeline?.reset()
        if usesFullUI { danmuCoordinator.invalidatePendingMessages() }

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

    @MainActor
    func refreshPlayback() {
        refreshPlayback(reportFailure: false)
    }

    @MainActor
    func refreshPlayback(reportFailure: Bool) {
        guard !playbackDiagnosticsEnded, !isTVUIAuditFixture else { return }
        // 续播重取播放参数:不重连弹幕、尽量静默
        let silent = currentPlayURL != nil
        if !silent, appViewModel.danmuSettingsViewModel.showDanmu {
            disConnectSocket()
        }
        getPlayArgs(silent: silent, diagnosticAction: .retriedPlayback,
                    reportRefreshFailure: usesFullUI && reportFailure)
    }

    @MainActor
    func retryCurrentPlayer() {
        guard !playbackDiagnosticsEnded else { return }
        pendingPlayerFinish = nil
        completePendingReopen()
        cancelPlaybackRequests()
        playbackRequestGeneration = UUID()
        renewLiveStatusPolling()
        playerCoordinator?.playerLayer?.play()
    }

    func showToast(_ success: Bool, title: String, hideAfter: TimeInterval? = 1.5) {
        if usesFullUI { toastID = UUID() }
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
        if usesFullUI {
            guard settings.showDanmu else { return }
            danmakuTranslationPipeline.ingest(
                message, danmuSettings: settings, isTranslationSuspended: isDanmakuTranslationSuspended,
                onNativeTranslationFailure: { [weak self] _ in
                    guard let self, self.appViewModel.pluginAvailability.hasAvailablePlugins else { return }
                    self.showDanmuHint("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
                }
            ) { [weak self] message in
                self?.deliverDanmakuMessage(message)
            }
            return
        }
        let originalText = message.text
        guard settings.showDanmu, !settings.shouldBlockDanmu(originalText) else { return }
        if isDanmakuTranslationSuspended {
            deliverDanmakuMessage(message)
            return
        }
        danmakuTranslationPipeline.enqueue(message, onNativeTranslationFailure: { [weak self] _ in
            guard let self, self.appViewModel.pluginAvailability.hasAvailablePlugins else { return }
            self.showDanmuHint("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
        }) { [weak self] translatedMessage in
            guard let self,
                  !self.appViewModel.danmuSettingsViewModel.shouldBlockDanmu(originalText)
            else { return }
            self.deliverDanmakuMessage(translatedMessage)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        let settings = appViewModel.danmuSettingsViewModel
        guard settings.showDanmu else { return }
        let showColorDanmu = settings.showColorDanmu
        let alpha = settings.danmuAlpha
        let font = CGFloat(settings.danmuFontSize)
        danmuShootScheduler.enqueue { [danmuCoordinator, usesFullUI] in
            danmuCoordinator.shoot(message, showColorDanmu: showColorDanmu, alpha: alpha, font: font, usesFullUI: usesFullUI)
        }
    }
    
    func webSocketDidConnect() {
        // 首次连上提示"已连接",重连成功提示"已恢复"
        if usesFullUI {
            updateFullUIDanmakuStatus(.connected)
        } else {
            showDanmuHint(danmuHadDisconnected ? "弹幕已恢复" : "弹幕已连接")
        }
        danmuHadDisconnected = false
    }

    func webSocketDidDisconnect(error: Error?) {
        danmuHadDisconnected = true
        if usesFullUI {
            updateFullUIDanmakuStatus(.failed)
        } else if let error {
            showDanmuHint("弹幕连接已断开:\(error.localizedDescription)", isFailure: true)
        }
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        danmuHadDisconnected = true
        if usesFullUI {
            updateFullUIDanmakuStatus(.reconnecting)
        } else {
            showDanmuHint(maxAttempts > 0 ? "弹幕断开,正在重连… (\(attempt)/\(maxAttempts))" : "弹幕断开，正在重连…（第 \(attempt) 次）", isFailure: true)
        }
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
    private func showDanmuHint(_ text: String, autoHideAfter seconds: Double = 3.0, isFailure: Bool = false) {
        if isFailure {
            guard danmuFailureHintCount < 3 else { return }
            danmuFailureHintCount += 1
        }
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
        let fence = callbackFence
        let room = fence.room
        liveStatusPollingSession = LiveStatusPollingSession(check: {
            try await ApiManager.getCurrentRoomLiveState(
                roomId: room.roomId, userId: room.userId, liveType: room.liveType
            )
        }, onEnded: { [weak self] in
            guard let self, self.accepts(fence) else { return }
            self.stopLiveStatusPolling()
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.playerEndPlay, object: nil)
        }, onFailure: { error in
            Logger.warning("检查直播状态失败:\(error)", category: .network)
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

    @MainActor func reloadRoom(liveModel: LiveModel) {
        guard !playbackDiagnosticsEnded else { return }
        pendingReopenURL = nil
        pendingPlayerFinish = nil
        cancelPlaybackRequests()
        _playbackDiagnostics?.end()
        _playbackDiagnostics = nil
        _recoveryCoordinator?.stop()
        _recoveryCoordinator = nil
        hasSelectedInitialPlayback = false
        playbackRequestGeneration = UUID()
        playbackSelectionGeneration = UUID()
        stopLiveStatusPolling()
        currentPlayURL = nil
        currentRoomPlayArgs = nil
        if usesFullUI {
            currentCdnIndex = 0
            currentQualityIndex = 0
            currentPlayQualityString = "清晰度"
            currentPlayQualityQn = 0
            pendingLoginRequest = nil
            currentRoomIsLiked = appViewModel.favoriteViewModel.isFavorited(room: liveModel)
            currentRoomLikeLoading = false
            showToast = false
        }
        disConnectSocket()
        danmuFailureHintCount = 0
        danmuHadDisconnected = false
        KSOptions.isAutoPlay = true
        KSOptions.isSecondOpen = true
        subtitlePlayback.stop()
        self.currentRoom = liveModel
        isOnDemand = false
        getPlayArgs()
        recoveryCoordinator.start()
    }
}

extension RoomInfoViewModel: KSPlayerLayerDelegate {
    
    private func acceptsPlayerCallback(from layer: KSPlayerLayer) -> Bool {
        watchedPlayerLayer === layer
    }

    // A silent refresh leaves the old source playing. If it ends while resolving,
    // a successful replacement supersedes that event; a failed one still needs recovery.
    private func deferPlayerFinishIfResolving(layer: KSPlayerLayer, error: Error?) -> Bool {
        guard usesFullUI, playArgsTask != nil || qualitySwitchTask != nil else { return false }
        if pendingPlayerFinish?.player !== layer.player || pendingPlayerFinish?.error == nil || error != nil {
            pendingPlayerFinish = (layer, layer.player, error)
        }
        return true
    }

    private func deliverPendingPlayerFinish() {
        guard playArgsTask == nil, qualitySwitchTask == nil, let finish = pendingPlayerFinish else { return }
        pendingPlayerFinish = nil
        guard finish.layer.player === finish.player else { return }
        player(layer: finish.layer, finish: finish.error)
    }

    func player(layer: KSPlayer.KSPlayerLayer, state: KSPlayer.KSPlayerState) {
        #if canImport(KSPlayer)
        if usesFullUI, !playbackDiagnosticsEnded, playerCoordinator?.playerLayer === layer {
            livePlayerCallbacks.bind(to: layer)
        }
        #endif
        guard acceptsPlayerCallback(from: layer) else { return }
        playbackDiagnostics.engineStateChanged(mapKSPlayerEngineState(state), isPlaying: layer.player.isPlaying)
        #if canImport(KSPlayer)
        if usesFullUI { playbackDiagnostics.observeMediaState(state, on: layer) }
        #endif
        isPlaying = layer.player.isPlaying
        userPaused = !layer.player.isPlaying
        self.dynamicInfo = layer.player.dynamicInfo
        if state == .paused {
            showControlView = true
        }
        if layer.player.isPlaying {
            let fence = callbackFence
            let player = layer.player
            Task { @MainActor [weak self, weak layer, weak player] in
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard let self, let layer, self.accepts(fence), self.acceptsPlayerCallback(from: layer),
                      (!self.usesFullUI || layer.player === player), layer.player.isPlaying else { return }
                self.showControlView = false
            }
        }
        
        let currentSelection = RoomPlaybackResolver.selection(
            in: currentRoomPlayArgs,
            cdnIndex: currentCdnIndex,
            qualityIndex: currentQualityIndex
        )
        if let startPosition = currentSelection?.quality.playbackHints?.startPositionSeconds,
           startPosition > 0,
           state == .readyToPlay {
            #if canImport(KSPlayer)
            if usesFullUI {
                livePlayerCallbacks.seekToStartPosition(TimeInterval(startPosition), on: layer)
            } else {
                layer.seek(time: TimeInterval(startPosition), autoPlay: true) { _ in }
            }
            #else
            layer.seek(time: TimeInterval(startPosition), autoPlay: true) { _ in }
            #endif
        }
        // 状态变化喂给协调器:起播成功/抖动/终态的判定与熔断预算全在状态机内。
        if state == .playedToTheEnd, deferPlayerFinishIfResolving(layer: layer, error: nil) { return }
        recoveryCoordinator.stateChanged(mapKSPlayerEngineState(state))
    }

    func player(layer: KSPlayer.KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        #if canImport(KSPlayer)
        guard usesFullUI, acceptsPlayerCallback(from: layer) else { return }
        playbackDiagnostics.observeMediaTime(currentTime, on: layer)
        #endif
    }

    func player(layer: KSPlayer.KSPlayerLayer, finish error: Error?) {
        guard acceptsPlayerCallback(from: layer), !deferPlayerFinishIfResolving(layer: layer, error: error) else { return }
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
        Logger.error("[KSPlayer] non-retryable playback error on tvOS: \(errorMsg)", category: .player)
        checkLiveStatusOnError(error: error)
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
        guard !playbackDiagnosticsEnded, !isPlaybackRecovering else { return }
        let room = currentRoom
        let fence = callbackFence
        statusCheckTask?.cancel()
        statusCheckTask = Task {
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
            guard fence.allowsErrorPresentation(current: callbackFence, ended: playbackDiagnosticsEnded,
                                               cancelled: Task.isCancelled, recovering: isPlaybackRecovering) else { return }
            if offline {
                displayState = .streamerOffline
            } else {
                hasError = true
                currentError = error
                errorMessage = error.localizedDescription
                displayState = .error
            }
        }
    }

    /// 选择下一条可用 CDN。仅有 1 条时返回 nil,让上层走 refresh 分支。
    func nextCdnIndex() -> Int? {
        guard let args = currentRoomPlayArgs, args.count > 1 else { return nil }
        return (currentCdnIndex + 1) % args.count
    }

    func player(layer: KSPlayer.KSPlayerLayer, bufferedCount: Int, consumeTime: TimeInterval) {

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

// MARK: - PlaybackRecoveryHost
extension RoomInfoViewModel: PlaybackRecoveryHost {}
