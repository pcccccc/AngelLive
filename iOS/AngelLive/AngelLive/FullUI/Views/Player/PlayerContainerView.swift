//
//  PlayerContainerView.swift
//  AngelLive
//
//  Created by pangchong on 10/23/25.
//

import SwiftUI
import Combine
import AngelLiveCore
import AngelLiveDependencies
import UIKit
import QuartzCore
internal import AVFoundation

// MARK: - Vertical Live Mode Environment Key

struct VerticalLiveModeKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

// MARK: - Safe Area Insets Environment Key

struct SafeAreaInsetsKey: EnvironmentKey {
    static let defaultValue: EdgeInsets = EdgeInsets()
}

extension EnvironmentValues {
    @Entry var fullUIPlayerSurfaceIsActive = false

    var safeAreaInsetsCustom: EdgeInsets {
        get { self[SafeAreaInsetsKey.self] }
        set { self[SafeAreaInsetsKey.self] = newValue }
    }
}

/// 播放器容器视图
struct PlayerContainerView: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @ObservedObject var coordinator: KSVideoPlayer.Coordinator
    @ObservedObject var playerModel: KSVideoPlayerModel
    @State private var isVerticalLiveMode = false
    @State private var videoAspectRatio: CGFloat = 16.0 / 9.0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        PlayerContentView(
            playerCoordinator: coordinator,
            playerModel: playerModel,
            isVerticalLiveMode: $isVerticalLiveMode,
            videoAspectRatio: $videoAspectRatio
        )
            .environment(viewModel)
    }
}

struct PlayerContentView: View {

    @Environment(RoomInfoViewModel.self) private var viewModel
    @ObservedObject var playerCoordinator: KSVideoPlayer.Coordinator
    @ObservedObject var playerModel: KSVideoPlayerModel
    /// 与外层信息布局共用模式状态，控制层、弹幕和手势始终读取同一来源。
    @Binding var isVerticalLiveMode: Bool
    @Binding var videoAspectRatio: CGFloat
    var showsPortraitRoomSwitcher = false
    var keepsPortraitLayoutWhileDetecting = false
    var declaredOrientation: HostContentOrientation?
    var pendingLoadingRoom: LiveModel?
    var isCoveredByEntryLoading = false
    var onEntryVideoSize: (@MainActor (CGSize) -> Void)?
    var entryVLCPlaybackStarted: Binding<Bool>?
    var blocksPageSwipe: Binding<Bool>?

    private var usesVerticalPresentation: Bool {
        usesVerticalPresentation(forPortraitVideo: isVideoPortrait)
    }

    private func usesVerticalPresentation(forPortraitVideo portrait: Bool) -> Bool {
        if let declaredOrientation { return declaredOrientation == .portrait }
        return portrait && !usesExpandedLayout && landscapeLayout == nil
    }

    @State private var isVideoPortrait: Bool = false
    @State private var detectedVideoSize: CGSize?
    #if canImport(KSPlayer)
    private struct VideoGeometrySource: Equatable {
        let revision: Int
        let player: ObjectIdentifier
    }

    @State private var detectedVideoSource: VideoGeometrySource?
    @State private var videoGeometryTicks = PassthroughSubject<KSPlayerLayer, Never>()
    #endif
    @State private var danmakuAvoidance = DanmakuSmartAvoidanceController()
    @State private var danmakuPlayerFrame: CGRect = .zero
    @State private var danmakuKSDisplayMode: DanmakuVideoDisplayMode = .fit
    @State private var isKSPlaybackLocallyVisible = false
    @State private var pictureInPicturePreparation: UUID?
    @State private var allowsDanmakuAfterSceneActivation = true
    @State private var vlcState: VLCPlaybackBridgeState = .buffering
    @State private var showVideoSetting = false
    @State private var showDanmakuSettings = false
    @State private var showVLCUnsupportedHint = false
    @State private var isControlPopupOpen = false
    @StateObject private var vlcPlaybackController = VLCPlaybackController()
    @State private var hasVLCStartedPlayback = false
    /// VLC 模式下的控制层显示/隐藏状态
    @State private var vlcMaskShow: Bool = true
    /// VLC 模式下的锁定状态
    @State private var vlcIsLocked: Bool = false
    /// Bug2 现场抓取:回前台诊断 watchdog 任务(纯只读采样 + 打日志,不改播放)。
    @State private var foregroundDiagnosticTask: Task<Void, Never>?
    /// 进后台时刻,回前台时据此算后台时长(卡死多与后台停留长短相关)。
    @State private var lastResignActiveAt: Date?
    /// 进后台前的播放意图,用于区分 C 类自动暂停与用户本来就暂停。
    @State private var backgroundPlaybackFence: PlaybackCallbackFence?
    @State private var wasPlayingBeforeBackground: Bool?
    /// 因未开启后台播放而在进后台时停掉了恢复协调器采样,回前台需重启。
    @State private var recoverySuspendedForBackground = false
    @State private var visibleRecoveryNotice: PlaybackRecoveryNotice?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.fullUIWindowContext) private var windowContext
    @Environment(\.fullUIPlayerIsFullscreen) private var isFullscreen
    @Environment(\.fullUILandscapePlayerLayout) private var landscapeLayout
    @Environment(\.fullUIPlayerUsesExpandedLayout) private var usesExpandedLayout
    @Environment(\.roomSwitcherPresentation) private var roomSwitcherPresentation: Binding<Bool>
    @Environment(\.verticalLiveControlsVisible) private var verticalLiveControlsVisible
    @Environment(\.verticalLiveControlPopupPresented) private var verticalLiveControlPopupPresented
    @Environment(\.portraitRoomLoadingCovered) private var portraitRoomLoadingCovered
    @Environment(\.portraitRoomAllowsDanmakuSampling) private var portraitRoomAllowsDanmakuSampling
    @Environment(\.fullUIPlayerSurfaceIsActive) private var isPlaybackSurfaceActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    // 检测设备是否为横屏
    private var isDeviceLandscape: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .compact ||
        horizontalSizeClass == .regular && verticalSizeClass == .compact
    }

    // 生成基于方向的唯一 key
    private var playerViewKey: String {
        "\(viewModel.currentPlayURL?.absoluteString ?? "")_\(isDeviceLandscape ? "landscape" : "portrait")"
    }

    private var useKSPlayer: Bool {
        viewModel.selectedPlayerKernel == .ksplayer && PlayerKernelSupport.isKSPlayerAvailable
    }

    private var isControlLocked: Bool {
        useKSPlayer ? playerModel.isLocked : vlcIsLocked
    }

    var body: some View {
        let hasStream = viewModel.currentPlayURL != nil
        GeometryReader { geometry in
            let playerHeight = calculatedHeight(for: geometry.size)

            playerContent
            .frame(
                width: geometry.size.width,
                height: isVerticalLiveMode ? nil : playerHeight
            )
            .frame(
                maxWidth: .infinity,
                maxHeight: isVerticalLiveMode ? .infinity : nil,
                alignment: .center
            )
            .background(usesExpandedLayout || isFullscreen ? Color.black : Color.clear)
            .overlay(alignment: .top) {
                if !isCoveredByEntryLoading, let notice = visibleRecoveryNotice {
                    PlayerRecoveryNoticeBanner(notice: notice)
                        .padding(.top, 16)
                        .padding(.horizontal, 16)
                        .transition(accessibilityReduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .accessibilityActions {
                if !isCoveredByEntryLoading, !viewModel.isOnDemand,
                   !showsPortraitRoomSwitcher || verticalLiveControlsVisible.wrappedValue {
                    Button("快速换台", action: presentRoomSwitcher)
                }
            }
        }
        .modifier(FullUIPlayerStatusBar(
            isLandscapeFullscreen: landscapeLayout != nil,
            hidesOutsideLandscape: hasStream && useKSPlayer && isFullscreen
        ))
        .environment(\.isVerticalLiveMode, isVerticalLiveMode)
        .onChange(of: usesVerticalPresentation, initial: true) { _, usesVerticalPresentation in
            isVerticalLiveMode = usesVerticalPresentation
            applyVideoFillMode(isVerticalLive: usesVerticalPresentation)
        }
        .onChange(of: viewModel.currentVideoFraming) { _, _ in
            #if canImport(KSPlayer)
            if let url = viewModel.currentPlayURL {
                if !detectVideoSizeIfReady(expectedURL: url, framingChanged: true), useKSPlayer,
                   declaredOrientation == .portrait {
                    applyPendingPortraitFraming()
                }
            }
            #endif
        }
        .onChange(of: danmakuAvoidanceInput) { _, input in syncDanmakuAvoidance(input) }
        .onChange(of: pictureInPicturePreparation == nil ? nil : danmakuMediaID) { previous, current in
            if previous != nil, previous != current { pictureInPicturePreparation = nil }
        }
        .onChange(of: viewModel.danmuSettings.showDanmu ? viewModel.danmuSettings.avoidanceMode : .off) { _, mode in
            if mode != .personPriority { pictureInPicturePreparation = nil }
            #if canImport(KSPlayer)
            if useKSPlayer, let layer = playerCoordinator.playerLayer {
                updateDanmakuKSPresentation(from: layer)
            }
            #endif
        }
        .task(id: pictureInPicturePreparation) { await waitForPictureInPictureStart() }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            allowsDanmakuAfterSceneActivation = false
            pictureInPicturePreparation = nil
            danmakuAvoidance.stop()
            // 记录进后台时刻,供回前台 watchdog 算后台时长。
            lastResignActiveAt = Date()
            backgroundPlaybackFence = viewModel.callbackFence
            if useKSPlayer {
                wasPlayingBeforeBackground = playerCoordinator.playerLayer?.player.isPlaying ?? playerCoordinator.state.isPlaying
                logForegroundLifecycleSnapshot(event: "willResignActive")
                // 未开启后台播放时,KSPlayer 进后台会主动暂停;协调器若继续采样,
                // 会把这次有意暂停误判为 stall,12s 后 changePlayUrl 重新拉流 → 后台又在播。
                // 此时停掉采样,回前台再恢复。开启后台播放/自动画中画(会强制开后台播放)时保持监控。
                if !PlayerSettingModel().enableBackgroundAudio {
                    viewModel.recoveryCoordinator.stop()
                    recoverySuspendedForBackground = true
                }
            } else {
                Logger.debug(
                    "[PlayerFlow] willResignActive kernel=\(viewModel.selectedPlayerKernel.rawValue), useKS=false, url=\(compactURL(viewModel.currentPlayURL))",
                    category: .player
                )
                vlcPlaybackController.enterBackground()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            guard useKSPlayer else { return }
            logForegroundLifecycleSnapshot(event: "didEnterBackground")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            guard useKSPlayer else { return }
            logForegroundLifecycleSnapshot(event: "willEnterForeground")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            guard !viewModel.playbackDiagnosticsEnded else { return }
            let resumesSameSource = backgroundPlaybackFence.map { viewModel.accepts($0) } ?? false
            backgroundPlaybackFence = nil
            allowsDanmakuAfterSceneActivation = true
            if useKSPlayer {
                logForegroundLifecycleSnapshot(event: "didBecomeActive")
                if recoverySuspendedForBackground {
                    recoverySuspendedForBackground = false
                    viewModel.recoveryCoordinator.start()
                    // 后台暂停是宿主/内核有意为之,回前台按进后台前的意图恢复播放。
                    if resumesSameSource, wasPlayingBeforeBackground == true,
                       let layer = playerCoordinator.playerLayer, layer.url == viewModel.currentPlayURL,
                       !layer.player.isPlaying {
                        layer.play()
                    }
                }
                // 返回前台时自动关闭画中画
                if let playerLayer = playerCoordinator.playerLayer as? KSComplexPlayerLayer,
                   playerLayer.isPictureInPictureActive {
                    playerLayer.pipStop(restoreUserInterface: true)
                }
                #if canImport(KSPlayer)
                // Bug2 现场抓取:回前台后做一段有界采样,自动判 A/B/C(画中画恢复另算,这里仍采更稳妥)。
                startForegroundDiagnosticWatch()
                #endif
            } else if resumesSameSource {
                vlcPlaybackController.becomeActive()
            }
        }
        .onChange(of: viewModel.recoveryNotice) { _, notice in
            showRecoveryNotice(notice)
        }
        .onAppear {
            #if canImport(KSPlayer)
            if useKSPlayer, let layer = playerCoordinator.playerLayer {
                updateDanmakuKSPresentation(from: layer)
            }
            #endif
            syncDanmakuAvoidance(danmakuAvoidanceInput)
            // KSPlayer 路径启动统一恢复协调器的 1Hz 采样;起播超时/stall/finish 全由它接管。
            guard useKSPlayer else { return }
            viewModel.recoveryCoordinator.start()
        }
        .onDisappear {
            pictureInPicturePreparation = nil
            danmakuAvoidance.stop()
            // 停掉协调器采样(stop 幂等,未启动也安全)。
            viewModel.recoveryCoordinator.stop()
            // 退出播放页时取消回前台 watchdog,避免悬挂任务持有 player。
            foregroundDiagnosticTask?.cancel()
            foregroundDiagnosticTask = nil
        }
        .onChange(of: playerCoordinator.state) {
            let state = playerCoordinator.state
            guard useKSPlayer else { return }
            #if canImport(KSPlayer)
            if let layer = playerCoordinator.playerLayer {
                updateDanmakuKSPresentation(from: layer)
            }
            #endif
            Logger.debug("[PlayerFlow] KS state changed -> \(state)", category: .player)
            #if canImport(KSPlayer)
            if state == .readyToPlay || state == .bufferFinished, let layer = playerCoordinator.playerLayer {
                probePendingVideoSize(on: layer)
            }
            #endif
        }
        #if canImport(KSPlayer)
        .onReceive(videoGeometryTicks, perform: probePendingVideoSize)
        .onReceive(playerCoordinator.timemodel.$currentTime) { _ in
            if useKSPlayer, let layer = playerCoordinator.playerLayer {
                updateDanmakuKSPresentation(from: layer)
            }
        }
        #endif
        .onChange(of: showVideoSetting) { _, isPresented in
            guard !useKSPlayer, isPresented else { return }
            Logger.debug("[PlayerFlow] VLC setting tapped, show unsupported hint", category: .player)
            showVideoSetting = false
            showVLCUnsupportedHint = true
        }
        .roomPlayerSheet(isPresented: $showDanmakuSettings) {
            DanmakuSettingsSheet(isPresented: $showDanmakuSettings)
        }
        .alert("提示", isPresented: $showVLCUnsupportedHint) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("VLC 内核暂不支持视频信息统计。")
        }
        .onChange(of: isControlLocked || isControlPopupOpen || showVideoSetting
            || showDanmakuSettings || showVLCUnsupportedHint, initial: true) { _, blocked in
            blocksPageSwipe?.wrappedValue = blocked
        }
        .onDisappear {
            blocksPageSwipe?.wrappedValue = false
            guard !useKSPlayer else { return }
            // 兜底关闭会话，真正停播在 VLC 视图 onDisappear 中处理，避免重复 stop。
            Logger.debug(
                "[PlayerFlow] PlayerContentView onDisappear, deactivate VLC session, url=\(compactURL(viewModel.currentPlayURL))",
                category: .player
            )
            vlcPlaybackController.deactivateSession()
            hasVLCStartedPlayback = false
            vlcState = .stopped
        }
    }

    // 计算视频高度
    private func calculatedHeight(for size: CGSize) -> CGFloat {
        let shouldFillHeight = isFullscreen || usesExpandedLayout || isVerticalLiveMode
        let calculatedByRatio = size.width / videoAspectRatio

        return shouldFillHeight ? size.height : calculatedByRatio
    }

    private func presentRoomSwitcher() {
        guard !viewModel.isOnDemand, !isControlLocked,
              !isControlPopupOpen,
              !roomSwitcherPresentation.wrappedValue else {
            return
        }
        if showsPortraitRoomSwitcher,
           !verticalLiveControlsVisible.wrappedValue || verticalLiveControlPopupPresented.wrappedValue {
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        roomSwitcherPresentation.wrappedValue = true
    }

    private var portraitRoomSwitcherAction: (() -> Void)? {
        guard showsPortraitRoomSwitcher, !viewModel.isOnDemand else { return nil }
        return presentRoomSwitcher
    }

    // MARK: - Player Content

    private var playerContent: some View {
        ZStack {
            if let playURL = viewModel.currentPlayURL {
                configuredPlayerSurface(playURL: playURL)
            }

            loadingScreen

            if !isCoveredByEntryLoading, let playURL = viewModel.currentPlayURL {
                playerOverlays(playURL: playURL)
            }
        }
        .coordinateSpace(name: DanmakuPlayerCoordinateSpace.surface)
    }

    private var loadingScreen: some View {
        let room = portraitRoomLoadingCovered || isCoveredByEntryLoading ? nil : loadingRoom
        return ZStack {
            if let room {
                let diagnostics = room == viewModel.currentRoom
                    ? PlayerLoadingDiagnostics(viewModel: viewModel, layer: useKSPlayer ? playerCoordinator.playerLayer : nil)
                    : PlayerLoadingDiagnostics()
                PlayerLoadingScreen(
                    room: room, diagnostics: diagnostics,
                    verticalCenter: isVerticalLiveMode ? PlayerLoadingScreen.portraitCenter : PlayerLoadingScreen.detailCenter
                )
                    .ignoresSafeArea(isFullscreen || isVerticalLiveMode ? .container : [], edges: .all)
                    .allowsHitTesting(false)
                    .transition(accessibilityReduceMotion ? .identity : PlayerLoadingScreen.transition)
            }
        }
        .animation(accessibilityReduceMotion || room != nil ? nil : PlayerLoadingScreen.fade, value: room == nil)
    }

    private var loadingRoom: LiveModel? {
        guard isInitialStreamLoading else { return nil }
        return pendingLoadingRoom ?? viewModel.currentRoom
    }

    private func playerOverlays(playURL: URL) -> some View {
        ZStack {
            #if canImport(KSPlayer)
            if useKSPlayer {
                Color.clear
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .liveSubtitleOverlay(
                        coordinator: playerCoordinator,
                        playback: viewModel.subtitlePlayback,
                        playbackIdentity: "\(playURL.absoluteString)_\(viewModel.selectedPlayerKernel.rawValue)",
                        bottomPadding: isDeviceLandscape ? 48 : 16
                    )
            }
            #endif

            // 竖屏直播模式使用专用控制层，普通模式使用统一控制层
            #if canImport(KSPlayer)
            if isVerticalLiveMode && useKSPlayer {
                VerticalLiveControllerView(
                    model: playerModel,
                    onOpenRoomSwitcher: portraitRoomSwitcherAction,
                    onTogglePictureInPicture: toggleKSPictureInPicture
                )
            } else {
                UnifiedPlayerControlOverlay(
                    bridge: controlBridge,
                    showVideoSetting: $showVideoSetting,
                    showDanmakuSettings: $showDanmakuSettings,
                    isPopupPresented: $isControlPopupOpen,
                    playerLayer: { useKSPlayer ? playerCoordinator.playerLayer : nil }
                )
            }
            #else
            UnifiedPlayerControlOverlay(
                bridge: controlBridge,
                showVideoSetting: $showVideoSetting,
                showDanmakuSettings: $showDanmakuSettings,
                isPopupPresented: $isControlPopupOpen
            )
            #endif

        }
        #if canImport(KSPlayer)
        .modifier(VideoStatisticsPresentation(model: playerModel, isShowing: Binding(
            get: { useKSPlayer && showVideoSetting }, set: { showVideoSetting = $0 }
        )))
        #endif
    }

    private func configuredPlayerSurface(playURL: URL) -> some View {
        ZStack {
            // KSVideoPlayerView is empty until this task assigns model.url.
            // Keep an independent view mounted so the task can start.
            Color.clear.allowsHitTesting(false)
            compatiblePlayerSurface(playURL: playURL)
        }
            .task(id: "\(playURL.absoluteString)_\(viewModel.selectedPlayerKernel.rawValue)") { @MainActor in
                guard !Task.isCancelled, viewModel.currentPlayURL == playURL else { return }
                Logger.debug(
                    "[PlayerFlow] player task start, kernel=\(viewModel.selectedPlayerKernel.rawValue), url=\(compactURL(playURL))",
                    category: .player
                )
                detectedVideoSize = nil
                if useKSPlayer {
                    #if canImport(KSPlayer)
                    // Reset for every URL/kernel task before touching the player. The
                    // layer can still expose the previous URL while the new one loads.
                    if !keepsPortraitLayoutWhileDetecting {
                        resetVideoGeometry()
                    }
                    detectedVideoSource = nil
                    configureModelIfNeeded(playURL: playURL)
                    bindPlayerCallbacks(playerCoordinator)
                    if declaredOrientation == .portrait { applyPendingPortraitFraming() }
                    detectVideoSizeIfReady(expectedURL: playURL)
                    #endif
                } else {
                    await MainActor.run {
                        Logger.debug("[PlayerFlow] task prepare VLC defaults", category: .player)
                        withAnimation(.easeInOut(duration: 0.2)) {
                            videoAspectRatio = 16.0 / 9.0
                            isVideoPortrait = false
                            isVerticalLiveMode = declaredOrientation == .portrait
                            hasVLCStartedPlayback = false
                        }
                    }
                }
            }
            .onChange(of: playURL) { _, _ in
                Logger.debug("[PlayerFlow] playURL changed -> \(compactURL(playURL)), reset detect states", category: .player)
                // 切换视频时重置为默认 16:9 比例并重新检测
                if !keepsPortraitLayoutWhileDetecting {
                    videoAspectRatio = 16.0 / 9.0
                    isVideoPortrait = false
                    isVerticalLiveMode = declaredOrientation == .portrait
                }
                #if canImport(KSPlayer)
                detectedVideoSource = nil
                #endif
                detectedVideoSize = nil
                hasVLCStartedPlayback = false
                if useKSPlayer && !keepsPortraitLayoutWhileDetecting {
                    applyVideoFillMode(isVerticalLive: declaredOrientation == .portrait)
                }
                // task(id: playURL.absoluteString) 会自动触发重新检测
            }
    }

    @MainActor
    private func showRecoveryNotice(_ notice: PlaybackRecoveryNotice?) {
        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2)) {
            visibleRecoveryNotice = notice
        }
        guard let notice else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard visibleRecoveryNotice?.id == notice.id else { return }
            withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2)) {
                visibleRecoveryNotice = nil
            }
        }
    }

    @ViewBuilder
    private func compatiblePlayerSurface(playURL: URL) -> some View {
        if useKSPlayer {
            #if canImport(KSPlayer)
            KSVideoPlayerView(
                model: playerModel,
                subtitleDataSource: nil,
                liftCycleBlock: { coordinator, isDisappear in
                    if !isDisappear {
                        bindPlayerCallbacks(coordinator)
                        if declaredOrientation == .portrait, detectedVideoSize == nil { applyPendingPortraitFraming() }
                    }
                },
                showsControlLayer: false,
                danmakuAvoidance: danmakuAvoidance,
                danmakuAvoidanceInput: danmakuAvoidanceInput,
                playerFrame: danmakuPlayerFrame,
                onPlayerFrameChanged: { danmakuPlayerFrame = $0 }
            )
            .frame(maxWidth: .infinity, maxHeight: isVerticalLiveMode ? .infinity : nil)
            #else
            vlcPlayerView(playURL: playURL)
            #endif
        } else {
            vlcPlayerView(playURL: playURL)
        }
    }

    private func vlcPlayerView(playURL: URL) -> some View {
        let revision = viewModel.playbackMediaRevision
        let fence = viewModel.callbackFence
        return VLCVideoPlayerView(url: playURL, options: viewModel.playerOption, controller: vlcPlaybackController) { state in
            guard !viewModel.playbackDiagnosticsEnded, viewModel.currentRoom == fence.room,
                  viewModel.playbackMediaRevision == revision, viewModel.currentPlayURL == playURL else { return }
            Logger.debug(
                "[PlayerFlow] VLC bridge callback state=\(state), url=\(compactURL(playURL)), sessionActive=\(vlcPlaybackController.isSessionActive)",
                category: .player
            )
            vlcState = state
            switch state {
            case .playing:
                viewModel.isPlaying = true
                hasVLCStartedPlayback = true
                if viewModel.currentPlayURL == playURL {
                    entryVLCPlaybackStarted?.wrappedValue = true
                }
            case .error:
                viewModel.isPlaying = false
                if isCoveredByEntryLoading, viewModel.accepts(fence),
                   vlcPlaybackController.isSessionActive {
                    viewModel.playErrorMessage = "播放失败"
                }
            case .paused, .stopped:
                viewModel.isPlaying = false
            case .buffering:
                break
            }
        }
        .onAppear {
            Logger.debug("[PlayerFlow] VLC surface onAppear, activate session, url=\(compactURL(playURL))", category: .player)
            vlcPlaybackController.activateSession()
        }
        .onDisappear {
            Logger.debug("[PlayerFlow] VLC surface onDisappear, stop + deactivate, url=\(compactURL(playURL))", category: .player)
            vlcPlaybackController.deactivateSession()
            vlcPlaybackController.stop()
            hasVLCStartedPlayback = false
            vlcState = .stopped
        }
        // VLC 模式下的单击手势，切换控制层显示/隐藏
        .contentShape(Rectangle())
        .onTapGesture {
            if !vlcIsLocked { vlcMaskShow.toggle() }
        }
        .frame(maxWidth: .infinity, maxHeight: isVerticalLiveMode ? .infinity : nil)
        .clipped()
        .ignoresSafeArea(isFullscreen || isVerticalLiveMode ? .container : [], edges: .all)
    }

    private var isInitialStreamLoading: Bool {
        if let pendingLoadingRoom, pendingLoadingRoom != viewModel.currentRoom { return true }
        if viewModel.isLoading || viewModel.isResolvingPlaybackSource { return true }
        guard let playURL = viewModel.currentPlayURL else { return true }
        if useKSPlayer {
            #if canImport(KSPlayer)
            let layerURL = playerCoordinator.playerLayer?.url
            guard layerURL == playURL else { return true }
            switch playerCoordinator.state {
            case .paused, .playedToTheEnd:
                return false
            default:
                return !viewModel.hasPlaybackProgress(for: layerURL)
            }
            #else
            return false
            #endif
        }
        // VLC 还未首次进入播放状态时视为加载中
        return !hasVLCStartedPlayback && vlcState != .error && vlcState != .stopped
    }

    private func activatePlaybackSurface() -> Bool {
        guard let surfaceID = viewModel.playbackSurfaceID else { return false }
        return PlaybackSessionRegistry.shared.activate(surfaceID)
    }

    private var danmakuMediaID: String? {
        guard let url = viewModel.currentPlayURL else { return nil }
        let mediaID = "\(viewModel.currentRoom.id)|\(viewModel.playbackMediaRevision)"
        #if canImport(KSPlayer)
        if useKSPlayer, let layer = playerCoordinator.playerLayer, layer.url == url {
            return "\(mediaID)|\(ObjectIdentifier(layer.player))"
        }
        #endif
        return mediaID
    }

    private var canShowDanmakuAvoidance: Bool {
        viewModel.supportsDanmu && viewModel.danmuSettings.showDanmu
            && viewModel.danmuSettings.avoidanceMode != .off
            && isPlaybackSurfaceActive && scenePhase == .active && allowsDanmakuAfterSceneActivation
            && portraitRoomAllowsDanmakuSampling && !isCoveredByEntryLoading && !isInitialStreamLoading
            && !isVerticalLiveMode && !usesVerticalPresentation
            && !danmakuPlayerFrame.isEmpty
    }

    private var danmakuAvoidanceInput: DanmakuAvoidanceInput? {
        #if canImport(KSPlayer)
        guard useKSPlayer, canShowDanmakuAvoidance, let mediaID = danmakuMediaID,
              let layer = playerCoordinator.playerLayer, layer.url == viewModel.currentPlayURL,
              isKSPlaybackLocallyVisible, pictureInPicturePreparation == nil,
              !layer.isPictureInPictureActive else { return nil }
        return DanmakuAvoidanceInput(
            mode: viewModel.danmuSettings.avoidanceMode,
            showDanmu: true,
            isActivelyLocallyVisible: true,
            mediaID: mediaID,
            videoSize: detectedVideoSize ?? .zero,
            containerSize: danmakuPlayerFrame.size,
            displayMode: danmakuKSDisplayMode
        )
        #else
        return nil
        #endif
    }

    private func syncDanmakuAvoidance(_ input: DanmakuAvoidanceInput?) {
        if let input {
            danmakuAvoidance.update(input, playerLayer: useKSPlayer ? playerCoordinator.playerLayer : nil)
        } else {
            danmakuAvoidance.stop()
        }
    }

    private func toggleKSPictureInPicture() {
        guard activatePlaybackSurface(),
              let playerLayer = playerCoordinator.playerLayer as? KSComplexPlayerLayer else { return }
        if playerLayer.isPictureInPictureActive {
            playerLayer.pipStop(restoreUserInterface: true)
        } else {
            if viewModel.danmuSettings.avoidanceMode == .personPriority,
               viewModel.danmuSettings.showDanmu, !isVerticalLiveMode {
                pictureInPicturePreparation = UUID()
            }
            danmakuAvoidance.stop()
            playerLayer.pipStart()
        }
    }

    private func waitForPictureInPictureStart() async {
        guard let preparation = pictureInPicturePreparation else { return }
        defer {
            if pictureInPicturePreparation == preparation {
                pictureInPicturePreparation = nil
            }
        }
        // The first start can be delayed by KSPlayer. A failed attempt has no delegate
        // callback here; expire its hold once, then re-evaluate the actual PiP state.
        try? await Task.sleep(for: .seconds(2))
    }

    private var controlBridge: PlayerControlBridge {
        if useKSPlayer {
            return PlayerControlBridge(
                isPlaying: viewModel.isPlaying || playerCoordinator.state.isPlaying,
                isBuffering: playerCoordinator.playerLayer?.player.playbackState == .seeking
                    || (viewModel.engineState == .buffering && !viewModel.isPlaying
                        && !viewModel.playbackDiagnostics.isClockAdvancing),
                isInitialLoading: isInitialStreamLoading,
                supportsPictureInPicture: playerCoordinator.playerLayer is KSComplexPlayerLayer,
                togglePlayPause: {
                    guard activatePlaybackSurface() else { return }
                    if viewModel.isPlaying || playerCoordinator.state.isPlaying {
                        playerCoordinator.playerLayer?.pause()
                    } else {
                        playerCoordinator.playerLayer?.play()
                    }
                },
                refreshPlayback: {
                    guard activatePlaybackSurface() else { return }
                    viewModel.refreshPlayback()
                },
                togglePictureInPicture: toggleKSPictureInPicture,
                applyScaleMode: { _ in
                    applyVideoFillMode(isVerticalLive: usesVerticalPresentation)
                },
                isMaskShow: Binding(
                    get: { playerModel.config.isMaskShow },
                    set: { playerModel.config.isMaskShow = $0 }
                ),
                isLocked: Binding(
                    get: { playerModel.isLocked },
                    set: { playerModel.isLocked = $0 }
                )
            )
        }

        return PlayerControlBridge(
            isPlaying: viewModel.isPlaying,
            isBuffering: vlcState.isBuffering,
            isInitialLoading: isInitialStreamLoading,
            supportsPictureInPicture: vlcPlaybackController.isPictureInPictureSupported,
            togglePlayPause: {
                vlcPlaybackController.togglePlayPause()
            },
            refreshPlayback: {
                viewModel.refreshPlayback()
            },
            togglePictureInPicture: {
                vlcPlaybackController.togglePictureInPicture()
            },
            isMaskShow: $vlcMaskShow,
            isLocked: $vlcIsLocked
        )
    }

    // 判断是否需要限制宽度（横屏设备 + 竖屏视频）
    private var shouldLimitWidth: Bool {
        isDeviceLandscape && isVideoPortrait
    }

    #if canImport(KSPlayer)
    private func bindPlayerCallbacks(_ coordinator: KSVideoPlayer.Coordinator) {
        // A coordinator can outlive this surface. Send ticks to the mounted view without retaining it.
        let detected = $detectedVideoSource
        viewModel.setPlayerDelegate(playerCoordinator: coordinator) { [weak videoGeometryTicks, weak viewModel] layer in
            guard let viewModel else { return }
            let source = VideoGeometrySource(revision: viewModel.playbackMediaRevision, player: ObjectIdentifier(layer.player))
            if detected.wrappedValue != source { videoGeometryTicks?.send(layer) }
        }
    }

    private func probePendingVideoSize(on layer: KSPlayerLayer) {
        guard layer === playerCoordinator.playerLayer else { return }
        detectVideoSizeIfReady(expectedURL: layer.url)
    }

    private func updateDanmakuKSPresentation(from layer: KSPlayerLayer) {
        guard viewModel.danmuSettings.showDanmu, viewModel.danmuSettings.avoidanceMode != .off else { return }
        if pictureInPicturePreparation != nil, layer.isPictureInPictureActive { pictureInPicturePreparation = nil }
        let mode = PlayerVideoGeometry.danmakuDisplayMode(for: layer.player.contentMode)
        if danmakuKSDisplayMode != mode { danmakuKSDisplayMode = mode }
        let window = layer.player.view.window
        let visible = layer.state == .bufferFinished && layer.player.isPlaying && !layer.isPictureInPictureActive
            && window != nil && (windowContext?.window == nil || window === windowContext?.window)
        if isKSPlaybackLocallyVisible != visible { isKSPlaybackLocallyVisible = visible }
    }

    @MainActor
    private func resetVideoGeometry() {
        detectedVideoSize = nil
        videoAspectRatio = 16.0 / 9.0
        isVideoPortrait = false
        isVerticalLiveMode = declaredOrientation == .portrait
        applyVideoFillMode(isVerticalLive: isVerticalLiveMode)
    }

    /// KSMEPlayer 在媒体未就绪时会以窗口尺寸作为 naturalSize，不能据此决定直播画幅。
    @MainActor
    @discardableResult
    private func detectVideoSizeIfReady(expectedURL: URL, framingChanged: Bool = false) -> Bool {
        guard useKSPlayer,
              viewModel.currentPlayURL == expectedURL,
              let playerLayer = playerCoordinator.playerLayer,
              playerLayer.url == expectedURL else { return false }

        let source = VideoGeometrySource(revision: viewModel.playbackMediaRevision, player: ObjectIdentifier(playerLayer.player))
        if !framingChanged, detectedVideoSource == source { return true }
        guard let naturalSize = PlayerVideoGeometry.readyNaturalSize(of: playerLayer) else { return false }

        // 已校正旋转的显示尺寸决定画幅；新媒体或新内核必须重新确认。
        let ratio = naturalSize.width / naturalSize.height
        let isPortrait = ratio < 1
        let verticalLayout = usesVerticalPresentation(forPortraitVideo: isPortrait)
        if let mode = portraitContentMode(size: naturalSize, isVerticalLive: verticalLayout) {
            // A replacement player can have the same dimensions and a different content mode.
            applyContentMode(mode, isVerticalLive: verticalLayout)
        } else {
            applyContentMode(preferredContentMode, isVerticalLive: verticalLayout)
        }
        if detectedVideoSource == source, detectedVideoSize == naturalSize { return true }

        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2)) {
            videoAspectRatio = ratio
            isVideoPortrait = isPortrait
            detectedVideoSource = source
            detectedVideoSize = naturalSize
        }
        onEntryVideoSize?(naturalSize)
        Logger.debug("视频画幅已确认: \(naturalSize.width) x \(naturalSize.height), vertical=\(isPortrait)", category: .player)
        return true
    }
    #endif

    @MainActor
    private func applyVideoFillMode(isVerticalLive: Bool) {
        let mode = portraitContentMode(size: detectedVideoSize, isVerticalLive: isVerticalLive) ?? preferredContentMode
        applyContentMode(mode, isVerticalLive: isVerticalLive)
    }

    @MainActor
    private func applyPendingPortraitFraming() {
        guard !viewModel.isOnDemand else { return }
        if let mode = portraitContentMode(size: nil, isVerticalLive: true) {
            applyContentMode(mode, isVerticalLive: true)
        }
    }

    private func portraitContentMode(size: CGSize?, isVerticalLive: Bool) -> UIView.ContentMode? {
        if viewModel.isOnDemand { return isVerticalLive ? .scaleAspectFill : nil }
        let framing = LivePlaybackVideoFraming.resolve(aspectRatio: size.map { Double($0.width / $0.height) },
                                                      portraitPresentation: isVerticalLive,
                                                      hint: viewModel.currentVideoFraming)
        return framing.map { $0 == .fill ? .scaleAspectFill : .scaleAspectFit }
    }

    private var preferredContentMode: UIView.ContentMode {
        let setting = PlayerSettingModel()
        guard setting.hasUserSetVideoScaleMode else { return .scaleAspectFit }
        switch setting.videoScaleMode {
        case .fit: return .scaleAspectFit
        case .stretch: return .scaleToFill
        case .fill: return .scaleAspectFill
        }
    }

    @MainActor
    private func applyContentMode(_ mode: UIView.ContentMode, isVerticalLive: Bool) {
        let fills = mode == .scaleAspectFill
        let shouldClip = isVerticalLive || fills
        let playerLayer = playerCoordinator.playerLayer
        // 更新协调器的填充标志会同步修改播放器的 contentMode。
        let contentModeChanged = playerLayer?.player.contentMode != mode
        if playerCoordinator.isScaleAspectFill != fills { playerCoordinator.isScaleAspectFill = fills }

        guard let playerLayer else { return }
        let playerView = playerLayer.player.view
        let clipsChanged = playerView.clipsToBounds != shouldClip
        if playerLayer.player.contentMode != mode { playerLayer.player.contentMode = mode }
        if clipsChanged { playerView.clipsToBounds = shouldClip }
        if contentModeChanged || clipsChanged { playerView.setNeedsLayout() }
        #if canImport(KSPlayer)
        if playerLayer.subtitleView.contentMode != mode { playerLayer.subtitleView.contentMode = mode }
        updateDanmakuKSPresentation(from: playerLayer)
        #endif
    }

    /// 确保播放器模型只创建一次并与全局 coordinator / options 对齐
    private func configureModelIfNeeded(playURL: URL) {
        // 让模型使用外部的 coordinator 和当前 options
        if playerModel.config !== playerCoordinator {
            playerModel.config = playerCoordinator
        }
        playerModel.options = viewModel.playerOption

        // 仅当 URL 变化时才更新，避免重复创建/重置
        if playerModel.url != playURL {
            playerModel.url = playURL
        }
    }

    private func compactURL(_ url: URL?) -> String {
        guard let url else { return "nil" }
        let host = url.host ?? "unknown-host"
        return "\(host)\(url.path)"
    }

    #if canImport(KSPlayer)
    @MainActor
    private func logForegroundLifecycleSnapshot(event: String) {
        guard let player = playerCoordinator.playerLayer?.player else {
            Logger.debug(
                "[PlayerFlow] lifecycle event=\(event) player=nil intendedPlaying=\(String(describing: wasPlayingBeforeBackground))",
                category: .player
            )
            return
        }

        let info = player.dynamicInfo
        let head = player.currentPlaybackTime
        let buffered = max(0, player.playableTime - head)
        var surface = "view=\(type(of: player.view)) windowAttached=\(player.view.window != nil) hidden=\(player.view.isHidden)"
        if let metalView = player.view as? MetalPlayView,
           let metalLayer = metalView.drawable as? CAMetalLayer {
            surface += " metalDrawableSize=\(metalLayer.drawableSize) " +
                "metalBounds=\(metalLayer.bounds) metalSuperlayerAttached=\(metalLayer.superlayer != nil)"
        }
        Logger.info(
            "[PlayerFlow] lifecycle event=\(event) " +
                "engineState=\(viewModel.engineState) playerState=\(player.playbackState) " +
                "isPlaying=\(player.isPlaying) intendedPlaying=\(String(describing: wasPlayingBeforeBackground)) " +
                "playhead=\(String(format: "%.2f", head)) buffered=\(String(format: "%.2f", buffered))s " +
                "bytes=\(info.bytesRead) net=\(Int64(info.networkSpeed))B/s fps=\(String(format: "%.1f", Double(info.displayFPS))) " +
                "surface=\(surface)",
            category: .player
        )
    }

    // MARK: - Bug2 回前台诊断 watchdog(纯只读现场抓取)

    /// 回前台后做一段有界采样(1/2/3/5s),把 §3 观察矩阵需要的信号
    /// (引擎态 / 是否在播 / playhead 是否推进 / 吞吐是否归零 / 显示帧率)结构化打到
    /// `[PlayerFlow] FG-watch`,末尾自动给一条 A/B/C 判定。真机复现 Bug2 时据此锁方向,
    /// 不必盯 Console 逐条人肉判读。**纯只读,不触碰播放;** 退页/再次进后台会取消。
    ///
    /// 信号全部直接读 player 实例(`dynamicInfo` / `currentPlaybackTime` / `isPlaying`),
    /// 引擎态读 VM 发布的共享 `engineState`。HLS(KSAVPlayer)是协调器无 stall 采样的盲区(F6),
    /// 这里照采,kernel 经类型名识别免去额外 import。
    @MainActor
    private func startForegroundDiagnosticWatch() {
        foregroundDiagnosticTask?.cancel()
        guard let player = playerCoordinator.playerLayer?.player else {
            Logger.debug("[PlayerFlow] FG-watch skip: player nil", category: .player)
            return
        }
        let isHLS = String(describing: type(of: player)).contains("KSAVPlayer")
        let bgDuration = lastResignActiveAt.map { Date().timeIntervalSince($0) } ?? -1
        let basePlayhead = player.currentPlaybackTime
        let baseBytes = player.dynamicInfo.bytesRead
        let baseBuffered = max(0, player.playableTime - basePlayhead)
        Logger.info(
            "[PlayerFlow] FG-watch start bg=\(String(format: "%.0f", bgDuration))s " +
            "kernel=\(isHLS ? "KSAV/HLS" : "FFmpeg") state=\(viewModel.engineState) " +
            "playing=\(player.isPlaying) playhead=\(String(format: "%.2f", basePlayhead)) " +
            "buffered=\(String(format: "%.2f", baseBuffered))s " +
            "fps=\(String(format: "%.1f", Double(player.dynamicInfo.displayFPS)))",
            category: .player
        )

        foregroundDiagnosticTask = Task { @MainActor in
            let gaps: [UInt64] = [1, 1, 1, 2]   // 回前台后 1/2/3/5s 各采一次
            var elapsed = 0
            var lastPlayhead = basePlayhead
            var lastBytes = baseBytes
            // 末样信号(取最后一次采样,避开回前台瞬间 fps 抖动);verdict 全据此判。
            var lastFps = Double(player.dynamicInfo.displayFPS)
            var lastBuffered = baseBuffered
            var lastIsPlaying = player.isPlaying
            for gap in gaps {
                try? await Task.sleep(nanoseconds: gap * 1_000_000_000)
                if Task.isCancelled { return }
                guard let p = playerCoordinator.playerLayer?.player else { return }
                elapsed += Int(gap)
                let info = p.dynamicInfo
                let head = p.currentPlaybackTime
                let bytes = info.bytesRead
                let fps = Double(info.displayFPS)
                let buffered = max(0, p.playableTime - head)
                Logger.info(
                    "[PlayerFlow] FG-watch +\(elapsed)s state=\(viewModel.engineState) " +
                    "playing=\(p.isPlaying) Δplayhead=\(String(format: "%+.2f", head - lastPlayhead))s " +
                    "Δbytes=\(bytes - lastBytes) net=\(Int64(info.networkSpeed))B/s " +
                    "fps=\(String(format: "%.1f", fps)) " +
                    "drop=\(info.droppedVideoFrameCount + info.droppedVideoPacketCount) " +
                    "buffered=\(String(format: "%.2f", buffered))s",
                    category: .player
                )

                lastPlayhead = head
                lastBytes = bytes
                lastFps = fps
                lastBuffered = buffered
                lastIsPlaying = p.isPlaying
            }

            // 整窗判定:映射 Bug2 文档 §3。注意 bytesRead/networkSpeed 在 FFmpeg 内核恒为 0
            // (实测健康播放也是 0),故 verdict **不依赖吞吐**,改用 playhead 推进 + 出帧 + 缓冲走势。
            let advanced = (lastPlayhead - basePlayhead) > 0.3   // 音频/时钟推进(playhead 走)
            let fpsLive = lastFps > 0.5                          // 仍在出帧(视频没定格)
            let bufferDrained = lastBuffered < 1.0               // 缓冲耗尽 → 解复用/网络断供
            let state = viewModel.engineState
            let paused: Bool = { if case .paused = state { return true }; return false }()
            let ctx = "playhead\(advanced ? "进" : "停") fps=\(String(format: "%.1f", lastFps)) " +
                "buffered=\(String(format: "%.2f", lastBuffered))s state=\(state) " +
                "intendedPlaying=\(String(describing: wasPlayingBeforeBackground))"

            let verdict: String
            if advanced && fpsLive {
                verdict = "OK 已自行恢复(playhead 推进 + 出帧) | \(ctx)"
            } else if advanced && !fpsLive {
                // A 的典型形态:声音在走(playhead 推进)但画面定格(fps→0)。
                verdict = "A 渲染层 wedged:音频在播但视频定格(playhead 进 / fps≈0)" +
                    " → 补 GPU Frame Capture 查 currentDrawable | \(ctx)"
            } else if paused && !lastIsPlaying && wasPlayingBeforeBackground == true {
                verdict = "C 纯暂停未恢复(进后台前在播,回前台未恢复 play()) → 只补幂等 play(),禁止自动重建 | \(ctx)"
            } else if bufferDrained {
                verdict = "B 管线饿死:playhead 卡 + 缓冲耗尽(网络/解复用断供) → 先查取流/重连证据,禁止自动重建 | \(ctx)"
            } else {
                // playhead 卡死但缓冲仍在 → demuxer 填了缓冲却出不来帧,渲染/时钟 wedge。
                verdict = "A 渲染/时钟 wedged:playhead 卡但缓冲仍在(\(String(format: "%.1f", lastBuffered))s)" +
                    " → 补 GPU Frame Capture 确认 drawable | \(ctx)"
            }
            Logger.warning("[PlayerFlow] FG-watch verdict => \(verdict)", category: .player)
        }
    }
    #endif
}

// MARK: - Video Aspect Ratio Modifier

/// 视频比例修饰器
/// - 所有情况: 填满容器，无比例限制
private struct VideoAspectRatioModifier: ViewModifier {
    let aspectRatio: CGFloat?
    let isIPad: Bool
    let isLandscape: Bool

    func body(content: Content) -> some View {
        // 所有情况都填满容器，不设置 aspectRatio
        content
    }
}

// MARK: - 直播加载指示

private struct PlayerRecoveryNoticeBanner: View {
    let notice: PlaybackRecoveryNotice

    var body: some View {
        Text(notice.title)
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: 420)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .allowsHitTesting(false)
            .accessibilityLabel(notice.title)
    }
}
