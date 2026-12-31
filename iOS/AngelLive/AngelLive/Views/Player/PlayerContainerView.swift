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
    @Entry var playerSurfaceIsActive = false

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

    @Environment(RoomInfoViewModel.self) var viewModel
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
    var blocksPageSwipe: Binding<Bool>?

    var usesVerticalPresentation: Bool {
        usesVerticalPresentation(forPortraitVideo: isVideoPortrait)
    }

    func usesVerticalPresentation(forPortraitVideo portrait: Bool) -> Bool {
        PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: declaredOrientation,
            isPortraitVideo: portrait,
            usesExpandedLayout: usesExpandedLayout,
            hasLandscapeLayout: landscapeLayout != nil
        )
    }

    @State var isVideoPortrait: Bool = false
    @State var detectedVideoSize: CGSize?
    #if canImport(KSPlayer)
    struct VideoGeometrySource: Equatable {
        let revision: Int
        let player: ObjectIdentifier
    }

    @State var detectedVideoSource: VideoGeometrySource?
    @State private var videoGeometryTicks = PassthroughSubject<KSPlayerLayer, Never>()
    #endif
    @State private var danmakuAvoidance = DanmakuSmartAvoidanceController()
    @State private var danmakuPlayerFrame: CGRect = .zero
    @State private var danmakuKSDisplayMode: DanmakuVideoDisplayMode = .fit
    @State private var isKSPlaybackLocallyVisible = false
    @State private var pictureInPicturePreparation: UUID?
    @State private var allowsDanmakuAfterSceneActivation = true
    @State private var showVideoSetting = false
    @State private var showDanmakuSettings = false
    @State private var isControlPopupOpen = false
    /// Bug2 现场抓取:回前台诊断 watchdog 任务(纯只读采样 + 打日志,不改播放)。
    @State var foregroundDiagnosticTask: Task<Void, Never>?
    /// 进后台时刻,回前台时据此算后台时长(卡死多与后台停留长短相关)。
    @State private(set) var lastResignActiveAt: Date?
    /// 进后台前的播放意图,用于区分 C 类自动暂停与用户本来就暂停。
    @State private var backgroundPlaybackFence: PlaybackCallbackFence?
    @State private(set) var wasPlayingBeforeBackground: Bool?
    /// 因未开启后台播放而在进后台时停掉了恢复协调器采样,回前台需重启。
    @State private var recoverySuspendedForBackground = false
    @State private var visibleRecoveryNotice: PlaybackRecoveryNotice?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.appWindowContext) private var windowContext
    @Environment(\.playerIsFullscreen) var isFullscreen
    @Environment(\.landscapePlayerLayout) private var landscapeLayout
    @Environment(\.playerUsesExpandedLayout) private var usesExpandedLayout
    @Environment(\.roomSwitcherPresentation) private var roomSwitcherPresentation: Binding<Bool>
    @Environment(\.verticalLiveControlsVisible) private var verticalLiveControlsVisible
    @Environment(\.verticalLiveControlPopupPresented) private var verticalLiveControlPopupPresented
    @Environment(\.portraitRoomLoadingCovered) var portraitRoomLoadingCovered
    @Environment(\.portraitRoomAllowsDanmakuSampling) private var portraitRoomAllowsDanmakuSampling
    @Environment(\.playerSurfaceIsActive) private var isPlaybackSurfaceActive
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion

    // 检测设备是否为横屏
    private var isDeviceLandscape: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .compact ||
        horizontalSizeClass == .regular && verticalSizeClass == .compact
    }

    // 生成基于方向的唯一 key
    private var playerViewKey: String {
        "\(viewModel.currentPlayURL?.absoluteString ?? "")_\(isDeviceLandscape ? "landscape" : "portrait")"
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
        .modifier(PlayerStatusBar(
            isLandscapeFullscreen: landscapeLayout != nil,
            hidesOutsideLandscape: hasStream && isFullscreen
        ))
        .environment(\.isVerticalLiveMode, isVerticalLiveMode)
        .onChange(of: usesVerticalPresentation, initial: true) { _, usesVerticalPresentation in
            isVerticalLiveMode = usesVerticalPresentation
            applyVideoFillMode(isVerticalLive: usesVerticalPresentation)
        }
        .onChange(of: viewModel.currentVideoFraming) { _, _ in
            #if canImport(KSPlayer)
            if let url = viewModel.currentPlayURL {
                if !detectVideoSizeIfReady(expectedURL: url, framingChanged: true),
                   usesVerticalPresentation {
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
            if let layer = playerCoordinator.playerLayer {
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
            wasPlayingBeforeBackground = playerCoordinator.playerLayer?.player.isPlaying ?? playerCoordinator.state.isPlaying
            logForegroundLifecycleSnapshot(event: "willResignActive")
            // 未开启后台播放时,KSPlayer 进后台会主动暂停;协调器若继续采样,
            // 会把这次有意暂停误判为 stall,12s 后 changePlayUrl 重新拉流 → 后台又在播。
            // 此时停掉采样,回前台再恢复。开启后台播放/自动画中画(会强制开后台播放)时保持监控。
            if !PlayerSettingModel().enableBackgroundAudio {
                viewModel.recoveryCoordinator.stop()
                recoverySuspendedForBackground = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            logForegroundLifecycleSnapshot(event: "didEnterBackground")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            logForegroundLifecycleSnapshot(event: "willEnterForeground")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
            guard let scene = notification.object as? UIScene, scene === windowContext?.windowScene else { return }
            guard !viewModel.playbackDiagnosticsEnded else { return }
            let resumesSameSource = backgroundPlaybackFence.map { viewModel.accepts($0) } ?? false
            backgroundPlaybackFence = nil
            allowsDanmakuAfterSceneActivation = true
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
        }
        .onChange(of: viewModel.recoveryNotice) { _, notice in
            showRecoveryNotice(notice)
        }
        .onAppear {
            #if canImport(KSPlayer)
            if let layer = playerCoordinator.playerLayer {
                updateDanmakuKSPresentation(from: layer)
            }
            #endif
            syncDanmakuAvoidance(danmakuAvoidanceInput)
            // KSPlayer 路径启动统一恢复协调器的 1Hz 采样;起播超时/stall/finish 全由它接管。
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
        .task(id: danmakuPresentationMediaID) {
            await observeDanmakuPresentation()
        }
        #endif
        .roomPlayerSheet(isPresented: $showDanmakuSettings) {
            DanmakuSettingsSheet(isPresented: $showDanmakuSettings)
        }
        .onChange(of: playerModel.isLocked || isControlPopupOpen || showVideoSetting
            || showDanmakuSettings, initial: true) { _, blocked in
            blocksPageSwipe?.wrappedValue = blocked
        }
        .onDisappear {
            blocksPageSwipe?.wrappedValue = false
        }
    }

    // 计算视频高度
    private func calculatedHeight(for size: CGSize) -> CGFloat {
        let shouldFillHeight = isFullscreen || usesExpandedLayout || isVerticalLiveMode
        let calculatedByRatio = size.width / videoAspectRatio

        return shouldFillHeight ? size.height : calculatedByRatio
    }

    private func presentRoomSwitcher() {
        guard !viewModel.isOnDemand, !playerModel.isLocked,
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

    private func playerOverlays(playURL: URL) -> some View {
        ZStack {
            #if canImport(KSPlayer)
            Color.clear
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .liveSubtitleOverlay(
                    coordinator: playerCoordinator,
                    playback: viewModel.subtitlePlayback,
                    playbackIdentity: "\(playURL.absoluteString)_\(viewModel.selectedPlayerKernel.rawValue)",
                    bottomPadding: isDeviceLandscape ? 48 : 16
                )
            #endif

            // 竖屏直播模式使用专用控制层，普通模式使用统一控制层
            #if canImport(KSPlayer)
            if isVerticalLiveMode {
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
                    playerLayer: { playerCoordinator.playerLayer }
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
        .modifier(VideoStatisticsPresentation(model: playerModel, isShowing: $showVideoSetting))
        #endif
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
    var playerSurface: some View {
        #if canImport(KSPlayer)
        KSVideoPlayerView(
            model: playerModel,
            subtitleDataSource: nil,
            liftCycleBlock: { coordinator, isDisappear in
                if !isDisappear {
                    bindPlayerCallbacks(coordinator)
                    if usesVerticalPresentation, detectedVideoSize == nil { applyPendingPortraitFraming() }
                }
            },
            showsControlLayer: false,
            danmakuAvoidance: danmakuAvoidance,
            danmakuAvoidanceInput: danmakuAvoidanceInput,
            playerFrame: danmakuPlayerFrame,
            onPlayerFrameChanged: { danmakuPlayerFrame = $0 }
        )
        .frame(maxWidth: .infinity, maxHeight: isVerticalLiveMode ? .infinity : nil)
        #endif
    }

    private var danmakuMediaID: String? {
        guard let url = viewModel.currentPlayURL else { return nil }
        let mediaID = "\(viewModel.currentRoom.id)|\(viewModel.playbackMediaRevision)"
        #if canImport(KSPlayer)
        if let layer = playerCoordinator.playerLayer, layer.url == url {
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
        guard canShowDanmakuAvoidance, let mediaID = danmakuMediaID,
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
            danmakuAvoidance.update(input, playerLayer: playerCoordinator.playerLayer)
        } else {
            danmakuAvoidance.stop()
        }
    }

    func toggleKSPictureInPicture() {
        guard activatePlaybackSurface(),
              let playerLayer = playerCoordinator.playerLayer as? KSComplexPlayerLayer else { return }
        if playerLayer.isPictureInPictureActive {
            playerLayer.pipStop(restoreUserInterface: true)
        } else {
            if viewModel.supportsDanmu, viewModel.danmuSettings.avoidanceMode == .personPriority,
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

    // 判断是否需要限制宽度（横屏设备 + 竖屏视频）
    private var shouldLimitWidth: Bool {
        isDeviceLandscape && isVideoPortrait
    }

    #if canImport(KSPlayer)
    func bindPlayerCallbacks(_ coordinator: KSVideoPlayer.Coordinator) {
        // A coordinator can outlive this surface. Send ticks to the mounted view without retaining it.
        let detected = $detectedVideoSource
        viewModel.setPlayerDelegate(playerCoordinator: coordinator) { [weak videoGeometryTicks, weak viewModel] layer in
            guard let viewModel else { return }
            let source = VideoGeometrySource(revision: viewModel.playbackMediaRevision, player: ObjectIdentifier(layer.player))
            if detected.wrappedValue != source { videoGeometryTicks?.send(layer) }
        }
    }

    private var danmakuPresentationMediaID: String? {
        guard canShowDanmakuAvoidance, playerCoordinator.state == .bufferFinished else { return nil }
        return danmakuMediaID
    }

    private func observeDanmakuPresentation() async {
        // PiP restoration and window attachment can change local visibility
        // without a new player state or geometry event.
        guard let mediaID = danmakuPresentationMediaID else { return }
        while !Task.isCancelled, danmakuPresentationMediaID == mediaID,
              let layer = playerCoordinator.playerLayer, layer.url == viewModel.currentPlayURL {
            updateDanmakuKSPresentation(from: layer)
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    func updateDanmakuKSPresentation(from layer: KSPlayerLayer) {
        guard viewModel.supportsDanmu, viewModel.danmuSettings.showDanmu,
              viewModel.danmuSettings.avoidanceMode != .off else { return }
        if pictureInPicturePreparation != nil, layer.isPictureInPictureActive { pictureInPicturePreparation = nil }
        let mode = PlayerVideoGeometry.danmakuDisplayMode(for: layer.player.contentMode)
        if danmakuKSDisplayMode != mode { danmakuKSDisplayMode = mode }
        let window = layer.player.view.window
        let visible = layer.state == .bufferFinished && layer.player.isPlaying && !layer.isPictureInPictureActive
            && window != nil && (windowContext?.window == nil || window === windowContext?.window)
        if isKSPlaybackLocallyVisible != visible { isKSPlaybackLocallyVisible = visible }
    }
    #endif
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
