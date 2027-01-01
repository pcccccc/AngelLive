//
//  RoomPlayerView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies
import Combine
import AppKit
import SharedAssets

struct RoomPlayerView: View {
    let room: LiveModel
    let onClose: (@MainActor () -> Void)?
    let onExitFullscreen: (@MainActor () -> Bool)?
    let onRouteShortDrama: ((LiveModel) -> Void)?
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(HistoryModel.self) private var historyModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.macPlayerWindowAspectController) private var windowAspectController
    @State private var viewModel: RoomInfoViewModel
    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @StateObject private var playbackSession = KSPlayerPlaybackSession(
        role: .primary,
        supportedGlobalCapabilities: [.audioFocus, .nowPlaying, .remoteCommands]
    )
    @State private var sleepActivity: NSObjectProtocol?
    @State private var playerWindow: NSWindow?
    @State private var volume: Float = 1.0
    @State private var isMuted = false
    @State private var didCleanup = false
    @State private var visibleRecoveryNotice: PlaybackRecoveryNotice?
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @State private var lockedQualityToast: ToastMessage?
    let categoryRooms: CategoryRoomListModel?
    let windowRequestID: UUID?
    @State private var showRoomSwitcher = false
    @State private var showVideoSettings = false
    @State private var roomSwitchTask: Task<Void, Never>?
    @State private var switchingRoom: LiveModel?
    @State private var roomSwitchFailure: (room: LiveModel, message: String)?
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    init(
        room: LiveModel,
        categoryRooms: CategoryRoomListModel? = nil,
        windowRequestID: UUID? = nil,
        onClose: (@MainActor () -> Void)? = nil,
        onExitFullscreen: (@MainActor () -> Bool)? = nil,
        onRouteShortDrama: ((LiveModel) -> Void)? = nil
    ) {
        self.room = room
        self.onClose = onClose
        self.onExitFullscreen = onExitFullscreen
        self.onRouteShortDrama = onRouteShortDrama
        self.categoryRooms = categoryRooms
        self.windowRequestID = windowRequestID
        self._viewModel = State(initialValue: RoomInfoViewModel(room: room))
    }

    private var canShowLiveSubtitleSurface: Bool {
        switch viewModel.displayState {
        case .loading, .playing:
            return true
        case .error, .streamerOffline:
            return false
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                playerSurface(for: viewModel)

                danmuOverlay(for: geometry.size)

                #if canImport(KSPlayer)
                if canShowLiveSubtitleSurface, let url = viewModel.currentPlayURL {
                    Color.clear
                        .allowsHitTesting(false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .liveSubtitleOverlay(
                            coordinator: coordinator,
                            playback: viewModel.subtitlePlayback,
                            playbackIdentity: url.absoluteString,
                            bottomPadding: 64
                        )
                }
                #endif

                MacRoomControls(
                    viewModel: viewModel, coordinator: coordinator, volume: $volume, isMuted: $isMuted,
                    showVideoInfo: $showVideoSettings, roomSwitcherVisible: $showRoomSwitcher,
                    window: playerWindow, onClose: onClose, onExitFullscreen: onExitFullscreen
                )

                if let notice = visibleRecoveryNotice {
                    VStack {
                        MacPlayerRecoveryNoticeBanner(notice: notice)
                            .padding(.top, 16)
                            .padding(.horizontal, 16)
                            .transition(accessibilityReduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                if showRoomSwitcher {
                    ZStack(alignment: .trailing) {
                        Color.black.opacity(0.35)
                            .contentShape(Rectangle())
                            .onTapGesture { showRoomSwitcher = false }
                            .accessibilityHidden(true)
                        MacRoomSwitcherPanel(
                            currentRoom: viewModel.currentRoom,
                            favorites: favoriteModel.liveRoomList,
                            history: historyModel.watchList,
                            category: categoryRooms,
                            switchingRoom: switchingRoom,
                            failure: roomSwitchFailure,
                            onSelect: switchRoom,
                            onClose: { showRoomSwitcher = false }
                        )
                        .macPlayerDrawerPlacement(in: geometry.size)
                    }
                }
            }
        }
        .modifier(MacRoomNavigationTitle(room: viewModel.currentRoom))
        .toolbar(.hidden, for: .windowToolbar)
        .ignoresSafeArea()
        .focusable()
        .focusEffectDisabled()
        .background(PlayerWindowReferenceView(window: $playerWindow))
        .onAppear {
            viewModel.setPlayerDelegate(playerCoordinator: coordinator)
            viewModel.recoveryCoordinator.start()
            playbackSession.register()
            playbackSession.attach(playerLayer: coordinator.playerLayer)
            if playerWindow?.isKeyWindow == true {
                playbackSession.activate()
            }
            disableWindowBackgroundDrag()
            windowAspectController?.setPlaybackActive(true)
            historyModel.addHistory(room: viewModel.currentRoom)
        }
        .onKeyPress(.return) {
            if let window = playerWindow {
                window.toggleFullScreen(nil)
            }
            return .handled
        }
        .task {
            await viewModel.loadPlayURL()
        }
        .onChange(of: room) { _, newRoom in
            guard newRoom != viewModel.currentRoom else { return }
            switchRoom(newRoom)
        }
        .onChange(of: windowRequestID) { _, _ in
            if room != viewModel.currentRoom {
                switchRoom(room)
            } else {
                roomSwitchTask?.cancel()
                switchingRoom = nil
                roomSwitchFailure = nil
                viewModel.reactivateDirectStreamIfNeeded()
            }
        }
        .onDisappear {
            roomSwitchTask?.cancel()
            SupportDiagnosticsService.shared.recordAction(
                .closedRoom,
                context: viewModel.currentRoom.macPlaybackDiagnosticContext()
            )
            playbackSession.invalidate()
            cleanupPlayer()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            guard let closedWindow = notification.object as? NSWindow else { return }
            if closedWindow === playerWindow {
                roomSwitchTask?.cancel()
                playbackSession.invalidate()
                cleanupPlayer()
                return
            }
            // 其他播放窗口关闭时，重新应用当前窗口的音频设置，避免状态被意外重置。
            DispatchQueue.main.async {
                applyAudioSettings()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let keyWindow = notification.object as? NSWindow,
                  keyWindow == playerWindow
            else { return }
            playbackSession.attach(playerLayer: coordinator.playerLayer)
            playbackSession.activate()
        }
        .onChange(of: viewModel.isPlaying) { _, isPlaying in
            if isPlaying {
                preventSleep()
            } else {
                allowSleep()
            }
            disableWindowBackgroundDrag()
            syncWindowAspectRatio()
        }
        .onChange(of: viewModel.hasObservedPlaybackProgress) { _, observed in
            if observed {
                syncWindowAspectRatio()
            }
        }
        .onChange(of: viewModel.videoNaturalSize) { syncWindowAspectRatio() }
        .onChange(of: viewModel.recoveryNotice) { _, notice in
            showRecoveryNotice(notice)
        }
        .onChange(of: coordinator.state) { _, _ in
            playbackSession.attach(playerLayer: coordinator.playerLayer)
            disableWindowBackgroundDrag()
            syncWindowAspectRatio()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                viewModel.resumeDanmakuTranslationAfterBackground()
            case .background:
                viewModel.suspendDanmakuTranslationForBackground()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .sheet(item: $authenticationRecoveryRequest) { request in
            NavigationStack {
                MacAccountManagementView(recoveryPluginIDs: request.pluginIDs)
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 600, minHeight: 480)
        }
        // 画质菜单点击「登录后可用」档位：复用登录恢复 sheet
        .onChange(of: viewModel.pendingLoginRequest?.id) { _, _ in
            guard let request = viewModel.pendingLoginRequest else { return }
            authenticationRecoveryRequest = request
            viewModel.clearQualityNotice()
        }
        // 会员档位等只提示不切换；播放器窗口没有全局 toast 浮层，这里就地展示
        .onChange(of: viewModel.lockedQualityNotice) { _, notice in
            guard let notice else { return }
            showLockedQualityToast(notice)
            viewModel.clearQualityNotice()
        }
        .overlay(alignment: .top) {
            if let toast = lockedQualityToast {
                ToastView(toast: toast)
                    .padding(.top, 48)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: lockedQualityToast)
        // 当前平台登录状态变化后重新取流，让被锁定的画质解锁
        .onReceive(
            NotificationCenter.default.publisher(for: .platformSessionMetadataDidChange)
                .receive(on: RunLoop.main)
                .compactMap { $0.object as? String }
        ) { pluginId in
            guard pluginId == SandboxPluginCatalog.platform(for: viewModel.currentRoom.liveType)?.pluginId else { return }
            viewModel.refreshPlayback()
        }
    }

    private func switchRoom(_ room: LiveModel) {
        if MacRoomPlaybackRouting.isOnDemand(room), let onRouteShortDrama {
            roomSwitchTask?.cancel()
            showRoomSwitcher = false
            onRouteShortDrama(room)
            return
        }
        roomSwitchTask?.cancel()
        switchingRoom = room
        roomSwitchFailure = nil
        roomSwitchTask = Task { @MainActor in
            do {
                try await viewModel.switchRoom(to: room)
                try Task.checkCancellation()
                historyModel.addHistory(room: viewModel.currentRoom)
                visibleRecoveryNotice = nil
                lockedQualityToast = nil
                switchingRoom = nil
            } catch is CancellationError {
                if !Task.isCancelled, switchingRoom == room { switchingRoom = nil }
            } catch {
                guard !Task.isCancelled, switchingRoom == room else { return }
                switchingRoom = nil
                roomSwitchFailure = (room, error.localizedDescription)
            }
        }
    }

    private func showLockedQualityToast(_ message: String) {
        let toast = ToastMessage(icon: "lock.fill", message: message, type: .info)
        lockedQualityToast = toast
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if lockedQualityToast == toast {
                lockedQualityToast = nil
            }
        }
    }

    private func preventSleep() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
            reason: "Video playback in progress"
        )
    }

    private func allowSleep() {
        if let activity = sleepActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sleepActivity = nil
        }
    }

    private func cleanupPlayer() {
        guard !didCleanup else { return }
        didCleanup = true
        viewModel.endPlaybackDiagnostics()
        coordinator.resetPlayer()
        allowSleep()
    }

    private func disableWindowBackgroundDrag() {
        DispatchQueue.main.async {
            playerWindow?.isMovableByWindowBackground = false
        }
    }

    private func applyAudioSettings() {
        guard let player = coordinator.playerLayer?.player else { return }
        player.isMuted = isMuted
        player.playbackVolume = volume
        if viewModel.isPlaying {
            coordinator.playerLayer?.play()
        }
    }
}

private extension RoomPlayerView {
    @ViewBuilder
    func playbackErrorActions(for viewModel: RoomInfoViewModel) -> some View {
        if viewModel.playError?.showsLoginAction == true, !viewModel.currentRoom.isHostProvided,
           let platform = SandboxPluginCatalog.platform(for: viewModel.currentRoom.liveType) {
            Button {
                authenticationRecoveryRequest = viewModel.authenticationRecovery
                    ?? AuthenticationRecoveryRequest(pluginIDs: [platform.pluginId])
            } label: {
                Text("登录 \(platform.displayName)")
            }
            .buttonStyle(.bordered)
        }
        Button("重试") {
            playbackSession.attach(playerLayer: nil)
            visibleRecoveryNotice = nil
            viewModel.beginManualRetry()
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    func playerSurface(for viewModel: RoomInfoViewModel) -> some View {
        if viewModel.displayState == .streamerOffline {
            AppEmptyStateView(icon: .tvOff, tone: .neutral, surface: .darkMedia,
                                 title: String(localized: "主播已下播"), message: viewModel.currentRoom.userName.orDash)
                .background(Color.black)
        } else if viewModel.displayState == .error {
            let message = viewModel.playErrorMessage.map { text in
                viewModel.playError.map { $0.showsLoginAction ? $0.liveParseMessage : text } ?? text
            }
            AppEmptyStateView(icon: .triangleAlert, tone: .warning, surface: .darkMedia,
                                 title: String(localized: "播放失败"), message: message) {
                HStack { playbackErrorActions(for: viewModel) }
            }
            .background(Color.black)
        } else {
            let layer = coordinator.playerLayer
            let isCurrentSource = viewModel.currentPlayURL != nil && layer?.url == viewModel.currentPlayURL
            let streamInfo = isCurrentSource && viewModel.startupStage != .fetchingSource
                ? layer?.player.dynamicInfo : nil
            let showsCover = !viewModel.hasObservedPlaybackProgress
                && (!isCurrentSource || isInitialStreamLoading(viewModel: viewModel))
            ZStack {
                if let url = viewModel.currentPlayURL, let options = viewModel.playerOption,
                   let fence = viewModel.assignedFence {
                    videoSurface(url: url, options: options, fence: fence)
                }

                ZStack {
                    if showsCover {
                        MacPlayerLoadingScreen(
                            room: viewModel.currentRoom,
                            stage: viewModel.startupStage,
                            dynamicInfo: streamInfo
                        )
                        .transition(accessibilityReduceMotion ? .identity : .asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
                .animation(accessibilityReduceMotion || showsCover ? nil : .easeOut(duration: 0.18), value: showsCover)
                .allowsHitTesting(false)
                if viewModel.hasObservedPlaybackProgress, isCurrentSource,
                   layer?.player.playbackState == .seeking ||
                    (coordinator.state == .buffering && layer?.player.loadState == .loading
                        && !viewModel.playbackDiagnostics.isClockAdvancing) {
                    MacStreamLoadingOverlay(dynamicInfo: streamInfo, stage: .buffering)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    func videoSurface(url: URL, options: PlayerOptions, fence: PlaybackCallbackFence) -> some View {
        MacVideoPlayer(coordinator: coordinator, url: url, options: options) { layer in
            guard viewModel.accepts(fence) else { return }
            viewModel.setPlayerDelegate(playerCoordinator: coordinator)
            playbackSession.attach(playerLayer: layer)
            layer.player.isMuted = isMuted
            layer.player.playbackVolume = volume
        }
        .onChange(of: ObjectIdentifier(options)) {
            windowAspectController?.resetForMediaChange()
            syncWindowAspectRatio()
        }
        .ignoresSafeArea()
    }

    @MainActor
    private func syncWindowAspectRatio() {
        guard let windowAspectController,
              let url = viewModel.currentPlayURL,
              let size = viewModel.videoNaturalSize else { return }
        let mediaKey = "\(viewModel.currentRoom.roomId)|\(url.absoluteString)"
        windowAspectController.updateVideoNaturalSize(size, mediaKey: mediaKey)
    }

    @MainActor
    func showRecoveryNotice(_ notice: PlaybackRecoveryNotice?) {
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

    /// 流首次加载（URL 已就绪但未开始播放）。
    /// 注意：.readyToPlay 是「准备好可以播」而非「已在播」，KSPlayer 此时尚未渲染帧。
    /// 不能用 viewModel.isPlaying 二次过滤，否则 .readyToPlay 与 .buffering 之间会闪一帧黑。
    func isInitialStreamLoading(viewModel: RoomInfoViewModel) -> Bool {
        if viewModel.hasObservedPlaybackProgress { return false }
        switch coordinator.state {
        case .paused, .playedToTheEnd, .error:
            return false
        default:
            return true
        }
    }

    @ViewBuilder
    func danmuOverlay(for containerSize: CGSize) -> some View {
        let settings = viewModel.danmuSettings
        if viewModel.supportsDanmu, settings.showDanmu, viewModel.currentPlayURL != nil {
            let topInset = MacPlayerChrome.inset + MacPlayerChrome.controlSize
            let config = danmuConfig(for: max(0, containerSize.height - topInset), index: settings.danmuAreaIndex)
            let danmuSize = CGSize(width: containerSize.width, height: config.height)
            let overlay = DanmuView(
                coordinator: viewModel.danmuCoordinator,
                usesBitmapRendering: true,
                size: danmuSize,
                fontSize: CGFloat(settings.danmuFontSize),
                speed: CGFloat(settings.danmuSpeed),
                paddingTop: CGFloat(settings.danmuTopMargin),
                paddingBottom: CGFloat(settings.danmuBottomMargin)
            )
            VStack(spacing: 0) {
                if config.position == .bottom {
                    Spacer()
                }

                let overlayY = config.position == .bottom ? containerSize.height - config.height : topInset
                MacDanmakuAvoidanceOverlay(
                    overlay: overlay,
                    coordinator: coordinator,
                    viewModel: viewModel,
                    roomID: viewModel.currentRoom.id,
                    playbackURL: viewModel.currentPlayURL,
                    showsVideo: viewModel.displayState == .playing,
                    window: playerWindow,
                    containerSize: containerSize,
                    overlayRect: CGRect(origin: CGPoint(x: 0, y: overlayY), size: danmuSize)
                )
                .frame(width: containerSize.width, height: config.height)
                .opacity(settings.showDanmu ? 1 : 0)

                if config.position == .top {
                    Spacer()
                }
            }
            .padding(.top, topInset)
            .frame(width: containerSize.width, height: containerSize.height)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.25), value: settings.danmuAreaIndex)
            .animation(.easeInOut(duration: 0.25), value: settings.danmuFontSize)
            .animation(.easeInOut(duration: 0.25), value: settings.danmuSpeed)
        } else {
            EmptyView()
        }
    }

    func danmuConfig(for containerHeight: CGFloat, index: Int) -> (height: CGFloat, position: DanmuPosition) {
        let ratios: [CGFloat] = [0.25, 0.5, 1.0, 0.5, 0.25]
        let clampedIndex = max(0, min(index, ratios.count - 1))
        let heightRatio = ratios[clampedIndex]
        let height = max(containerHeight * heightRatio, 1)

        if clampedIndex == 2 {
            return (height, .full)
        } else if clampedIndex >= 3 {
            return (height, .bottom)
        } else {
            return (height, .top)
        }
    }

    enum DanmuPosition {
        case top
        case bottom
        case full
    }
}
