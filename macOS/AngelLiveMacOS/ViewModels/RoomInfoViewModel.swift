//
//  RoomInfoViewModel.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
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

enum MacRoomSwitchError: LocalizedError {
    case unsupportedPlatform
    case noPlayableSource

    var errorDescription: String? {
        switch self {
        case .unsupportedPlatform: "此直播间的插件当前不可用"
        case .noPlayableSource: "此直播间暂无可用的播放源"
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
    var usesFullUI: Bool {
        didSet {
            if usesFullUI != oldValue {
                playerOption.enablesMacOSHighFrameRateClockTolerance = usesFullUI
            }
        }
    }
    var currentPlayURL: URL?
    var isLoading = false
    var playError: Error?
    var playErrorMessage: String?
    var displayState: PlayerDisplayState = .loading  // 播放器显示状态
    /// 画质面板点击「登录后可用」档位后，请求外层播放页弹出登录（登录协议 v1 authLimit）
    var pendingLoginRequest: AuthenticationRecoveryRequest?
    /// 点击会员等无法切换的锁定档位时的提示，由播放页以 toast 展示后清空
    var lockedQualityNotice: String?
    private var playArgsTask: Task<Void, Never>?
    @ObservationIgnored private var roomSwitchGeneration = UUID()
    /// 是否已成功加载过当前房间的播放地址
    private var hasLoadedPlayURL = false

    // 播放器相关属性
    var playerOption: PlayerOptions
    var currentRoomPlayArgs: [LiveQualityModel]?
    var currentPlayQualityString = "清晰度"
    var currentPlayQualityQn = 0
    var currentCdnIndex = 0  // 当前选中的线路索引
    var currentQualityIndex = 0  // 当前选中的清晰度索引
    var isPlaying = false
    private(set) var videoNaturalSize: CGSize?
    var isHLSStream = false  // 当前是否为 HLS 流
    private(set) var isOnDemand = false
    private struct DLNASource {
        let resource: DLNAMediaResource
        let streamFormat: LivePlaybackStreamFormat
    }

    private var dlnaSource: DLNASource?

    var dlnaCastResource: DLNAMediaResource? {
        // A same-URL reopen may temporarily clear the URL before the layer is ready.
        guard usesFullUI, let source = dlnaSource, currentPlayURL == source.resource.url else { return nil }
        return source.resource
    }

    // Compatibility also depends on time. Recheck expiring URLs at menu/picker entry.
    func revalidateDLNACastResource() {
        guard usesFullUI, let source = dlnaSource else { return }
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

    /// 需要重新取流的清晰度切换任务，用于取消之前的请求
    private var qualitySwitchTask: Task<Void, Never>?

    // MARK: - 统一播放恢复协调器
    /// 卡顿检测 + 自动恢复的单一状态机,替换原 stall watchdog + managed retry(与 iOS/tvOS 共用一份)。
    /// 状态机本体在 AngelLiveCore(可单测);胶水(采样/动作映射)在 AngelLiveDependencies。
    /// 当前监视的 playerLayer,供 sample provider 读取 KSPlayer dynamicInfo。
    @ObservationIgnored private weak var playerCoordinator: KSVideoPlayer.Coordinator?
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
        disconnectSocket()
        playbackSelectionGeneration = UUID()
        playbackRequestGeneration = UUID()
        _playbackDiagnostics?.end()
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
        // macOS:起播 12s。stall 监控开启(KSAVPlayer 路径由采样源内部豁免 → 返回 nil)。
        PlaybackRecoveryFactory.make(host: self, config: .desktopTV(stallMonitoringEnabled: true),
                                     diagnostics: playbackDiagnostics, observesMediaCallbacks: usesFullUI)
    }

    // 弹幕相关属性
    private let danmakuSession = DanmakuSessionCoordinator()
    var danmuMessages: [ChatMessage] = []
    var danmuCoordinator = DanmuView.Coordinator() // 屏幕弹幕协调器
    let danmuShootScheduler = DanmakuShootScheduler() // §6.2 去突发:把批量弹幕摊开逐条发射
    private let danmakuTranslationPipeline = DanmakuTranslationPipeline()
    private var isDanmakuTranslationSuspended = false
    var danmuSettings = DanmuSettingModel() // 弹幕设置模型
    var supportsDanmu: Bool {
        PlatformCapability.supports(.danmaku, for: currentRoom.liveType)
    }

    init(room: LiveModel, usesFullUI: Bool) {
        self.usesFullUI = usesFullUI
        self.currentRoom = room

        // 初始化播放器选项
        KSOptions.isAutoPlay = true
        // 关闭双路自动重开，避免在弱网/失败时频繁重连导致 stop 循环
        KSOptions.isSecondOpen = false
        let option = PlayerOptions()
        if usesFullUI {
            option.enablesMacOSHighFrameRateClockTolerance = true
        }
        option.userAgent = PlayerConstants.defaultUserAgent
        option.registerRemoteControll = false
        #if canImport(KSPlayer)
        // FullUI owns window sizing; portrait media must not stretch the user's window.
        option.automaticWindowResize = false
        #endif
        // Rotate portrait streams during decoding. KSPlayer's macOS fallback rotates the
        // NSViewRepresentable root layer during layout, which can leave the video scaled
        // and offset after SwiftUI/AppKit relayouts.
        option.isRotateByFilter = true
        self.playerOption = option
    }

    /// 恢复协调器是否正在自动续播(重新取参/切源)。用于静默刷新,避免全屏错误页打断。
    @MainActor
    private var isPlaybackRecovering: Bool {
        if case .recovering = _recoveryCoordinator?.phase { return true }
        return false
    }

    // 加载播放地址
    @MainActor
    func loadPlayURL(force: Bool = false) async {
        guard !Task.isCancelled, let task = startLoadingPlayURL(force: force) else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @MainActor
    @discardableResult
    private func startLoadingPlayURL(force: Bool) -> Task<Void, Never>? {
        guard !playbackDiagnosticsEnded, force || !hasLoadedPlayURL,
              playArgsTask == nil || (usesFullUI && force) else { return nil }
        completePendingReopen()
        cancelPlaybackRequests()
        playbackRequestGeneration = UUID()
        let request = playbackRequestGeneration
        let fence = callbackFence
        playbackDiagnostics.fetchingSource()

        // 已在播时的强制刷新(含恢复阶梯 reloadPlayArgs):静默取新 URL,不全屏 loading/清错误态抢 UI
        let silentRefresh = force && hasLoadedPlayURL && currentPlayURL != nil
            && (!usesFullUI || (playError == nil && playErrorMessage == nil && displayState != .streamerOffline))
        if !silentRefresh {
            displayState = .loading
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
        let task = Task {
            defer {
                if request == playbackRequestGeneration {
                    if Task.isCancelled, !playbackDiagnosticsEnded, fence == callbackFence { isLoading = false }
                    playArgsTask = nil
                    deliverPendingPlayerFinish()
                }
            }
            guard accepts(fence) else { return }
            await SupportDiagnosticContext.$operationID.withValue(operationID) {
                await getPlayArgs(silent: silentRefresh, fence: fence)
            }
        }
        playArgsTask = task
        return task
    }

    /// 与 iOS 一致：目标房间的播放参数准备成功后才提交，失败继续播放原直播。
    @MainActor
    func switchRoom(to room: LiveModel) async throws {
        guard !playbackDiagnosticsEnded, !Task.isCancelled else { throw CancellationError() }
        let switchGeneration = UUID()
        roomSwitchGeneration = switchGeneration
        guard room != currentRoom else { return }
        do {
            try await switchRoom(to: room, generation: switchGeneration)
        } catch where Task.isCancelled || playbackDiagnosticsEnded || roomSwitchGeneration != switchGeneration {
            throw CancellationError()
        }
    }

    @MainActor
    private func switchRoom(to room: LiveModel, generation: UUID) async throws {
        func checkSwitch() throws {
            try Task.checkCancellation()
            guard generation == roomSwitchGeneration, !playbackDiagnosticsEnded else { throw CancellationError() }
        }
        try checkSwitch()
        guard let platform = SandboxPluginCatalog.platform(for: room.liveType) else {
            throw MacRoomSwitchError.unsupportedPlatform
        }
        let operationID = SupportDiagnosticsService.shared.recordAction(
            .openedRoom,
            context: SupportDiagnosticActionContext.room(room, additional: ["switchRoom": "true"])
        )
        let fetchedArgs = try await SupportDiagnosticContext.$operationID.withValue(operationID) {
            try await LiveParseJSPlatformManager.getPlayArgs(
                platform: platform, roomId: room.roomId, userId: room.userId
            )
        }
        try checkSwitch()
        let preferredIndex = await CDNPreferenceStore.shared.preferredIndex(
            in: fetchedArgs, pluginID: platform.pluginId
        ) ?? 0
        try checkSwitch()
        let automatic = RoomPlaybackResolver.initialSelection(
            in: fetchedArgs,
            preferredCdnIndex: preferredIndex,
            preference: PlayerSettingModel().defaultPlaybackQuality
        )
        guard let selection = RoomPlaybackResolver.selection(
            in: fetchedArgs, cdnIndex: automatic.cdnIndex, qualityIndex: automatic.qualityIndex
        ) ?? RoomPlaybackResolver.firstSelection(in: fetchedArgs) else {
            throw MacRoomSwitchError.noPlayableSource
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
            try checkSwitch()
            var hints = preparedQuality.playbackHints ?? LivePlaybackHints()
            hints.selectionBehavior = .direct
            preparedQuality.playbackHints = hints
            stagedArgs[selection.cdnIndex].qualitys[selection.qualityIndex] = preparedQuality
        }
        guard RoomPlaybackResolver.playableURL(
            for: stagedArgs[selection.cdnIndex].qualitys[selection.qualityIndex]
        ) != nil else {
            throw MacRoomSwitchError.noPlayableSource
        }
        try checkSwitch()

        pendingReopenURL = nil
        pendingPlayerFinish = nil
        cancelPlaybackRequests()
        disconnectSocket()
        danmuMessages.removeAll(keepingCapacity: true)
        danmuCoordinator.resetForRoomSwitch(showDanmu: danmuSettings.showDanmu)
        _recoveryCoordinator?.stop()
        _recoveryCoordinator = nil
        _playbackDiagnostics?.end()
        _playbackDiagnostics = nil
        playbackRequestGeneration = UUID()
        playbackSelectionGeneration = UUID()
        subtitlePlayback.stop()
        currentRoom = room
        if usesFullUI, let playerCoordinator { setPlayerDelegate(playerCoordinator: playerCoordinator) }
        dlnaSource = nil
        currentRoomPlayArgs = nil
        currentCdnIndex = 0
        currentQualityIndex = 0
        currentPlayQualityString = "清晰度"
        currentPlayQualityQn = 0
        isOnDemand = false
        playError = nil
        playErrorMessage = nil
        pendingLoginRequest = nil
        lockedQualityNotice = nil
        displayState = .playing
        hasLoadedPlayURL = false
        isLoading = true
        SupportDiagnosticContext.$operationID.withValue(operationID) {
            applyCurrentRoomPlayArgs(stagedArgs, preferredIndex: currentCdnIndex,
                                     initialSelection: (selection.cdnIndex, selection.qualityIndex))
        }
        recoveryCoordinator.start()
    }

    // 获取播放参数
    @MainActor
    private func getPlayArgs(silent: Bool, fence: PlaybackCallbackFence) async {
        guard accepts(fence) else { return }
        let room = fence.room
        do {
            guard let platform = SandboxPluginCatalog.platform(for: room.liveType) else {
                throw LiveParseError.liveParseError("不支持的平台", "\(room.liveType)")
            }
            let playArgs = try await LiveParseJSPlatformManager.getPlayArgs(
                platform: platform, roomId: room.roomId, userId: room.userId
            )
            await updateCurrentRoomPlayArgs(playArgs, fence: fence, silent: silent)
        } catch is CancellationError {
            if accepts(fence) { isLoading = false }
        } catch {
            guard accepts(fence) else { return }
            playbackDiagnostics.sourceUnavailable()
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
            self.displayState = .error
        }
    }

    @MainActor
    private func updateCurrentRoomPlayArgs(
        _ playArgs: [LiveQualityModel],
        fence: PlaybackCallbackFence,
        silent: Bool
    ) async {
        guard accepts(fence) else { return }
        var preferredIndex = currentCdnIndex
        if !hasLoadedPlayURL {
            let pluginID = SandboxPluginCatalog.platform(for: currentRoom.liveType)?.pluginId ?? currentRoom.liveType.rawValue
            if let learned = await CDNPreferenceStore.shared.preferredIndex(in: playArgs, pluginID: pluginID) {
                preferredIndex = learned
            }
            guard accepts(fence) else { return }
            if preferredIndex != currentCdnIndex {
                playbackDiagnostics.preferenceApplied(originalIndex: currentCdnIndex, chosenIndex: preferredIndex)
            }
        }
        applyCurrentRoomPlayArgs(playArgs, preferredIndex: preferredIndex, silent: silent)
    }

    @MainActor
    private func applyCurrentRoomPlayArgs(
        _ playArgs: [LiveQualityModel],
        preferredIndex: Int,
        silent: Bool = false,
        initialSelection: (cdnIndex: Int, qualityIndex: Int)? = nil
    ) {
        self.currentRoomPlayArgs = playArgs
        if playArgs.count == 0 {
            playbackDiagnostics.sourceUnavailable()
            self.isLoading = false
            if !silent && !isPlaybackRecovering {
                self.playErrorMessage = "暂无可用的播放源"
                self.displayState = .error
            }
            return
        }

        // 重新取参后尽量保持当前线路/清晰度,避免无感续播跳回默认档
        // 自动选择跳过插件标记为登录/会员才能看的档位（全部被锁时保持原逻辑）
        let firstLoad = !hasLoadedPlayURL
        // 由宿主入口传入 FullUI 模式；ShellUI 保持原有自动选择。
        let clamped = if firstLoad && usesFullUI {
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
        // Source resolution has committed. Selecting its quality must not cancel its own task.
        playArgsTask = nil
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
            currentPlayQualityString = usesFullUI
                ? PlaybackDisplay.qualityTitle(currentQuality, in: playArgs)
                : RoomPlaybackResolver.qualityDisplayTitle(in: playArgs, selection: tappedSelection)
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
        let debugContext = RoomPlaybackDebugContext(
            tappedSelection: tappedSelection,
            effectiveSelection: effectiveSelection
        )

        let displayTitle = usesFullUI
            ? PlaybackDisplay.qualityTitle(effectiveQuality, in: playArgs)
            : effectiveQuality.title
        currentPlayQualityString = displayTitle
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
            setPlayURL(resolvedURL, quality: effectiveQuality, source: "resolved", debugContext: debugContext)
            currentPlayQualityString = resolved.overrideTitle ?? displayTitle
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
    private func setPlayURL(
        _ url: URL,
        quality: LiveQualityDetail,
        source: String,
        debugContext: RoomPlaybackDebugContext? = nil
    ) {
        logSelectedStreamBeforePlayback(url, source: source, debugContext: debugContext)
        playError = nil
        playErrorMessage = nil
        displayState = .playing
        // Prepared sources can differ from the quality still listed in the menu.
        dlnaSource = usesFullUI ? makeDLNASource(url: url, quality: quality) : nil
        if usesFullUI { videoNaturalSize = nil }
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
        let message = "[PlayerDebug][macOS][WillPlay] source=\(source), platform=\(currentRoom.liveType.rawValue), roomId=\(currentRoom.roomId), tapped=\(tappedSummary), effective=\(effectiveSummary), finalQuality=\(currentPlayQualityString)(qn=\(currentPlayQualityQn)), players=\(selectedPlayers), url=\(url.absoluteString)"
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
            setPlayURL(url, quality: quality, source: "direct", debugContext: debugContext)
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
                                      source: source, debugContext: debugContext)
            self.deliverPendingPlayerFinish()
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
        let displayTitle = usesFullUI
            ? PlaybackDisplay.qualityTitle(quality, in: currentRoomPlayArgs)
            : RoomPlaybackResolver.qualityDisplayTitle(quality, in: currentRoomPlayArgs)

        currentPlayQualityString = resolved.overrideTitle ?? displayTitle
        currentPlayQualityQn = quality.qn
        playerOption.playerTypes = resolved.playerTypes
        isHLSStream = resolved.isHLS

        if let resolvedURL = resolved.overrideURL {
            setPlayURL(
                resolvedURL, quality: resolved.resolvedSelection?.quality ?? quality,
                source: source, debugContext: debugContext
            )
        } else if let url = RoomPlaybackResolver.playableURL(for: quality) {
            setPlayURL(url, quality: quality, source: source, debugContext: debugContext)
        }
        isLoading = false
    }

    @MainActor
    func setPlayerDelegate(playerCoordinator: KSVideoPlayer.Coordinator) {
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
        // Keep the Coordinator as KSPlayerLayerDelegate. Business behavior hangs
        // off KSPlayer's Coordinator callbacks instead of stealing delegate ownership.
        let room = currentRoom
        playerCoordinator.onStateChanged = { [weak self] layer, state in
            guard let self, !self.playbackDiagnosticsEnded, self.currentRoom == room else { return }
            self.player(layer: layer, state: state)
        }
        playerCoordinator.onFinish = { [weak self] layer, error in
            guard let self, !self.playbackDiagnosticsEnded, self.currentRoom == room else { return }
            self.player(layer: layer, finish: error)
        }
    }

    // MARK: - 弹幕相关方法

    /// 检查平台是否支持弹幕
    func platformSupportsDanmu() -> Bool {
        supportsDanmu
    }

    /// 添加系统消息到聊天列表
    @MainActor
    func addSystemMessage(_ message: String) {
        guard !usesFullUI else { return }
        let systemMsg = ChatMessage(
            userName: "系统",
            message: message,
            isSystemMessage: true
        )
        appendDanmuMessage(systemMsg)
    }

    /// 获取弹幕连接信息并连接
    func getDanmuInfo() {
        guard !playbackDiagnosticsEnded else { return }
        let room = currentRoom
        let result = danmakuSession.start(
            for: room, supported: platformSupportsDanmu(), delegate: self,
            isCurrent: { [weak self] in self?.playbackDiagnosticsEnded == false && self?.currentRoom == room },
            onResolving: { [weak self] in
                guard let self else { return }
                if usesFullUI {
                    updateDanmakuStatus(.connecting)
                } else {
                    addSystemMessage("正在连接弹幕服务器...")
                }
            },
            onCancelled: { [weak self] in
                guard let self, self.usesFullUI else { return }
                updateDanmakuStatus(nil)
            }
        ) { [weak self] error in
            guard let self else { return }
            Logger.error(error, message: "获取弹幕连接失败", category: .danmu)
            if usesFullUI {
                updateDanmakuStatus(.failed, issue: String(localized: "无法建立弹幕连接。"))
            } else {
                addSystemMessage("连接弹幕服务器失败：\(error.localizedDescription)")
            }
        }
        if case .unsupported = result { addSystemMessage("当前平台不支持查看弹幕/评论") }
    }

    /// 断开弹幕连接
    @MainActor
    func disconnectSocket() {
        if usesFullUI { updateDanmakuStatus(nil) }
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

    /// 刷新当前播放流
    @MainActor
    func refreshPlayback() {
        startLoadingPlayURL(force: true)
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
    func addDanmuMessage(text: String, userName: String = "观众") {
        guard !usesFullUI else { return }
        let message = ChatMessage(
            userName: userName,
            message: text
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
        if usesFullUI { updateDanmakuStatus(.connected) }
        else { addSystemMessage("弹幕服务器连接成功") }
        Logger.info("弹幕服务已连接", category: .danmu)
    }

    func webSocketDidDisconnect(error: Error?) {
        if usesFullUI {
            if error != nil {
                updateDanmakuStatus(.failed, issue: String(localized: "弹幕连接已断开。"))
            } else {
                updateDanmakuStatus(nil)
            }
        }
        if let error = error {
            if !usesFullUI { addSystemMessage("弹幕服务器已断开：\(error.localizedDescription)") }
            Logger.error(error, message: "弹幕服务断开", category: .danmu)
        }
    }

    func webSocketIsReconnecting(attempt: Int, maxAttempts: Int) {
        // 仅首次重连提示一次，避免聊天区被多次重试刷屏
        guard attempt == 1 else { return }
        if usesFullUI {
            updateDanmakuStatus(.reconnecting, issue: String(localized: "弹幕正在尝试重新连接。"))
        } else {
            addSystemMessage("弹幕连接断开，正在尝试重连…")
        }
    }

    func webSocketDidReceiveMessage(_ message: DanmakuDisplayMessage) {
        // 屏蔽词作用于 text:图片弹幕的 text 是降级文案,语义与纯文本弹幕一致
        let originalText = message.text
        let blockVersion = usesFullUI ? danmuSettings.blockedKeywordsVersion : nil
        guard !danmuSettings.shouldBlockDanmu(originalText) else { return }
        if isDanmakuTranslationSuspended {
            deliverDanmakuMessage(message)
            return
        }
        danmakuTranslationPipeline.enqueue(message, onNativeTranslationFailure: { [weak self] _ in
            guard let self, self.usesFullUI else { return }
            self.addSystemMessage("原生翻译不可用，可在翻译与字幕设置中配置大模型。")
        }) { [weak self] translatedMessage in
            guard let self else { return }
            if !self.usesFullUI || blockVersion != self.danmuSettings.blockedKeywordsVersion {
                guard !self.danmuSettings.shouldBlockDanmu(originalText) else { return }
            }
            self.deliverDanmakuMessage(translatedMessage)
        }
    }

    @MainActor
    private func deliverDanmakuMessage(_ message: DanmakuDisplayMessage) {
        // 将弹幕消息添加到聊天列表（底部气泡）
        addDanmuMessage(text: message.text, userName: message.nickname)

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
    // KSPlayer's naturalSize isn't observable and can change after readyToPlay.
    private func updateVideoSize(from layer: KSPlayerLayer) {
        let size = layer.player.naturalSize
        if videoNaturalSize != size { videoNaturalSize = size }
    }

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
        if usesFullUI { updateVideoSize(from: layer) }
        playbackDiagnostics.engineStateChanged(mapKSPlayerEngineState(state), isPlaying: layer.player.isPlaying)
        #if canImport(KSPlayer)
        if usesFullUI { playbackDiagnostics.observeMediaState(state, on: layer) }
        #endif
        isPlaying = layer.player.isPlaying
        // 当播放器开始播放时，停止 loading 状态
        if layer.player.isPlaying {
            isLoading = false
        }
        // 状态变化喂给协调器:起播成功/抖动/终态的判定与熔断预算全在状态机内。
        if state == .playedToTheEnd, deferPlayerFinishIfResolving(layer: layer, error: nil) { return }
        recoveryCoordinator.stateChanged(mapKSPlayerEngineState(state))
    }

    func player(layer: KSPlayer.KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        #if canImport(KSPlayer)
        guard usesFullUI, acceptsPlayerCallback(from: layer) else { return }
        updateVideoSize(from: layer)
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
        // 可重试错误交给协调器阶梯受控重建;预算用尽时协调器经 reportFailed 回落到下播/错误判定。
        if isRetryablePlaybackError(errorMsg) {
            Logger.warning("========== 🔴 [EOF-RECOVER] 播放中断(可重试)→ 无感续签重取地址续播 · reason=\(errorMsg) ==========", category: .player)
            recoveryCoordinator.finished(error: error)
            return
        }
        Logger.error("[KSPlayer] non-retryable playback error on macOS: \(errorMsg)", category: .player)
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
extension RoomInfoViewModel: PlaybackRecoveryHost {}
