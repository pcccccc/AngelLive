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
import Kingfisher
import SharedAssets

struct RoomPlayerView: View {
    let room: LiveModel
    let usesFullUI: Bool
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
    @State private var translationService = RoomTitleTranslationService.shared
    @State private var visibleRecoveryNotice: PlaybackRecoveryNotice?
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @State private var lockedQualityToast: ToastMessage?
    @State private var categoryRooms: CategoryRoomListModel?
    @State private var showRoomSwitcher = false
    @State private var showVideoSettings = false
    @State private var roomSwitchTask: Task<Void, Never>?
    @State private var switchingRoom: LiveModel?
    @State private var roomSwitchFailure: (room: LiveModel, message: String)?
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    init(
        room: LiveModel,
        usesFullUI: Bool,
        categoryRooms: CategoryRoomListModel? = nil,
        onClose: (@MainActor () -> Void)? = nil,
        onExitFullscreen: (@MainActor () -> Bool)? = nil,
        onRouteShortDrama: ((LiveModel) -> Void)? = nil
    ) {
        self.room = room
        self.usesFullUI = usesFullUI
        self.onClose = onClose
        self.onExitFullscreen = onExitFullscreen
        self.onRouteShortDrama = onRouteShortDrama
        self._categoryRooms = State(initialValue: categoryRooms)
        self._viewModel = State(initialValue: RoomInfoViewModel(room: room, usesFullUI: usesFullUI))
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
        @Bindable var viewModel = viewModel
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                playerSurface(for: viewModel)

                danmuOverlay(for: geometry.size)

                #if canImport(KSPlayer)
                if usesFullUI, canShowLiveSubtitleSurface, let url = viewModel.currentPlayURL {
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

                if usesFullUI {
                    MacFullUIRoomControls(
                        viewModel: viewModel, coordinator: coordinator, volume: $volume, isMuted: $isMuted,
                        showVideoInfo: $showVideoSettings, roomSwitcherVisible: $showRoomSwitcher,
                        window: playerWindow, onClose: onClose, onExitFullscreen: onExitFullscreen
                    )
                } else {
                    PlayerControlView(
                        room: viewModel.currentRoom, viewModel: viewModel, coordinator: coordinator,
                        volume: $volume, isMuted: $isMuted, showSettings: $showVideoSettings,
                        playerWindow: playerWindow, onClose: onClose
                    )
                }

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

                if usesFullUI, showRoomSwitcher {
                    ZStack(alignment: .trailing) {
                        Color.black.opacity(0.35)
                            .contentShape(Rectangle())
                            .onTapGesture { showRoomSwitcher = false }
                            .accessibilityHidden(true)
                        MacRoomSwitcherPanel(
                            currentRoom: viewModel.currentRoom,
                            favorites: favoriteModel.roomList,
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
        .navigationTitle(
            usesFullUI
                ? translationService.displayTitle(for: viewModel.currentRoom.roomTitle)
                : viewModel.currentRoom.roomTitle
        )
        .toolbar(.hidden, for: .windowToolbar)
        .ignoresSafeArea()
        .focusable()
        .focusEffectDisabled()
        .background(PlayerWindowReferenceView(window: $playerWindow))
        .onAppear {
            playbackSession.register()
            playbackSession.attach(playerLayer: coordinator.playerLayer)
            if playerWindow?.isKeyWindow == true {
                playbackSession.activate()
            }
            disableWindowBackgroundDrag()
            if usesFullUI {
                windowAspectController?.setPlaybackActive(true)
            }
            historyModel.addHistory(room: viewModel.currentRoom)
        }
        .onKeyPress(.space) {
            guard !usesFullUI else { return .ignored }
            if viewModel.isPlaying {
                coordinator.playerLayer?.pause()
            } else {
                coordinator.playerLayer?.play()
            }
            return .handled
        }
        .onKeyPress(.return) {
            if let window = playerWindow {
                window.toggleFullScreen(nil)
            }
            return .handled
        }
        .gesture(TapGesture(count: 2).onEnded { playerWindow?.toggleFullScreen(nil) },
                 including: usesFullUI ? .subviews : .all)
        .onKeyPress(.escape) {
            guard !usesFullUI else { return .ignored }
            if showRoomSwitcher {
                showRoomSwitcher = false
            } else if let window = playerWindow, window.styleMask.contains(.fullScreen) {
                if onExitFullscreen == nil { window.toggleFullScreen(nil) }
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !usesFullUI else { return .ignored }
            adjustVolume(by: 0.05)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !usesFullUI else { return .ignored }
            adjustVolume(by: -0.05)
            return .handled
        }
        .task {
            await viewModel.loadPlayURL()
        }
        .onChange(of: usesFullUI, initial: true) { _, enabled in
            viewModel.usesFullUI = enabled
        }
        .onChange(of: room) { _, newRoom in
            guard usesFullUI, newRoom != viewModel.currentRoom else { return }
            switchRoom(newRoom)
        }
        .onChange(of: MacPlayerCategoryHandoff.shared.requestID(for: room), initial: true) { _, requestID in
            guard usesFullUI, requestID != nil,
                  let entry = MacPlayerCategoryHandoff.shared.take(for: room) else { return }
            categoryRooms = entry.model
            // WindowGroup 会激活已有的同值窗口；它可能已在窗口内换到另一个房间。
            if room != viewModel.currentRoom { switchRoom(room) }
        }
        .roomTitleTranslationTask(
            viewModel.currentRoom.roomTitle,
            enabled: usesFullUI
        )
        .onDisappear {
            roomSwitchTask?.cancel()
            SupportDiagnosticsService.shared.recordAction(
                .closedRoom,
                context: SupportDiagnosticActionContext.room(viewModel.currentRoom)
            )
            playbackSession.invalidate()
            cleanupPlayer()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            guard let closedWindow = notification.object as? NSWindow else { return }
            if usesFullUI, closedWindow === playerWindow {
                roomSwitchTask?.cancel()
                playbackSession.invalidate()
                cleanupPlayer()
                return
            }
            // 其他播放窗口关闭时，重新应用当前窗口的音频设置，避免状态被意外重置。
            guard closedWindow != playerWindow else { return }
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
        .onAppear {
            // 启动统一恢复协调器的 1Hz 采样;起播超时/stall/finish 全由它接管。
            viewModel.recoveryCoordinator.start()
        }
        .sheet(item: $authenticationRecoveryRequest) { request in
            if usesFullUI {
                NavigationStack {
                    MacAccountManagementView(recoveryPluginIDs: request.pluginIDs)
                }
                .macSettingsSheetPresentation()
                .frame(minWidth: 600, minHeight: 480)
            } else {
                NavigationStack {
                    MacAccountManagementView(recoveryPluginIDs: request.pluginIDs)
                        .frame(minWidth: 620, minHeight: 420)
                }
            }
        }
        // 画质菜单点击「登录后可用」档位：复用登录恢复 sheet
        .onChange(of: viewModel.pendingLoginRequest?.id) { _, _ in
            guard let request = viewModel.pendingLoginRequest else { return }
            viewModel.pendingLoginRequest = nil
            authenticationRecoveryRequest = request
        }
        // 会员档位等只提示不切换；播放器窗口没有全局 toast 浮层，这里就地展示
        .onChange(of: viewModel.lockedQualityNotice) { _, notice in
            guard let notice else { return }
            viewModel.lockedQualityNotice = nil
            showLockedQualityToast(notice)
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
        if (usesFullUI && VodHostRouting.declaresVod(room)) || MacShortDramaRouting.isShortDrama(room),
           let onRouteShortDrama {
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
                historyModel.addHistory(room: room)
                visibleRecoveryNotice = nil
                lockedQualityToast = nil
                switchingRoom = nil
            } catch is CancellationError {
                // 最新一次选择拥有切换状态。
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
        viewModel.subtitlePlayback.stop()
        viewModel.endPlaybackDiagnostics()
        viewModel.recoveryCoordinator.stop()
        coordinator.resetPlayer()
        viewModel.disconnectSocket()
        allowSleep()
    }

    private func disableWindowBackgroundDrag() {
        DispatchQueue.main.async {
            playerWindow?.isMovableByWindowBackground = false
        }
    }

    private func adjustVolume(by delta: Float) {
        let newValue = min(1.0, max(0.0, volume + delta))
        guard newValue != volume else { return }
        volume = newValue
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
        if viewModel.playError?.showsLoginAction == true {
            Button {
                let platform = SandboxPluginCatalog.platform(for: viewModel.currentRoom.liveType)
                authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                    pluginIDs: platform.map { [$0.pluginId] } ?? []
                )
            } label: {
                let platformName = SandboxPluginCatalog.platform(for: viewModel.currentRoom.liveType)?.displayName
                Text(platformName.map { "登录 \($0)" } ?? "选择登录平台")
            }
            .buttonStyle(.bordered)
        }
        Button("重试") {
            viewModel.displayState = .loading
            viewModel.refreshPlayback()
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder
    func playerSurface(for viewModel: RoomInfoViewModel) -> some View {
        if viewModel.displayState == .streamerOffline {
            if usesFullUI {
                FullUIEmptyStateView(icon: .tvOff, tone: .neutral, surface: .darkMedia,
                                     title: String(localized: "主播已下播"), message: viewModel.currentRoom.userName.orDash)
                    .background(Color.black)
            } else {
                VStack(spacing: 20) {
                    Image(systemName: "tv.slash")
                        .font(.system(size: 60))
                        .foregroundColor(.gray)
                    Text("主播已下播")
                        .font(.title2)
                        .foregroundColor(.white)
                    Text(viewModel.currentRoom.userName.orDash)
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            }
        } else if viewModel.displayState == .error {
            let message = viewModel.playErrorMessage.map { text in
                viewModel.playError.map { $0.showsLoginAction ? $0.liveParseMessage : text } ?? text
            }
            if usesFullUI {
                FullUIEmptyStateView(icon: .triangleAlert, tone: .warning, surface: .darkMedia,
                                     title: String(localized: "播放失败"), message: message) {
                    HStack { playbackErrorActions(for: viewModel) }
                }
                .background(Color.black)
            } else {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 60))
                        .foregroundColor(.orange)
                    Text("播放失败")
                        .font(.title2)
                        .foregroundColor(.white)
                    if let message {
                        Text(message)
                            .font(.subheadline)
                            .foregroundColor(.gray)
                    }
                    playbackErrorActions(for: viewModel)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            }
        } else if usesFullUI {
            let layer = coordinator.playerLayer
            let isCurrentSource = viewModel.currentPlayURL != nil && layer?.url == viewModel.currentPlayURL
            let streamInfo = isCurrentSource && viewModel.startupStage != .fetchingSource
                ? layer?.player.dynamicInfo : nil
            let showsCover = !viewModel.hasObservedPlaybackProgress
                && (!isCurrentSource || isInitialStreamLoading(viewModel: viewModel))
            ZStack {
                if let url = viewModel.currentPlayURL {
                    videoSurface(url: url, viewModel: viewModel)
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
        } else if let url = viewModel.currentPlayURL {
            ZStack {
                videoSurface(url: url, viewModel: viewModel)

                if shouldShowStreamLoading(viewModel: viewModel) {
                    MacStreamLoadingOverlay(
                        dynamicInfo: coordinator.playerLayer?.player.dynamicInfo,
                        stage: viewModel.startupStage
                    )
                }
            }
        } else {
            ZStack {
                Color.black
                KFImage(URL(string: viewModel.currentRoom.roomCover))
                    .placeholder {
                        ZStack {
                            Color.black
                            Image("placeholder")
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .opacity(0.5)
                        }
                    }
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 24)
                    .overlay(Color.black.opacity(0.5))
                    .clipped()

                MacStreamLoadingOverlay(dynamicInfo: nil, stage: viewModel.startupStage)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    func videoSurface(url: URL, viewModel: RoomInfoViewModel) -> some View {
        MacFullUIVideoPlayer(coordinator: coordinator, url: url, options: viewModel.playerOption)
            .onAppear {
                viewModel.setPlayerDelegate(playerCoordinator: coordinator)
                applyAudioSettings()
            }
            .onChange(of: viewModel.currentPlayURL) { _, _ in
                if usesFullUI {
                    windowAspectController?.resetForMediaChange()
                }
                // URL 变化时重新绑定业务回调和采样 layer。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    viewModel.setPlayerDelegate(playerCoordinator: coordinator)
                    applyAudioSettings()
                    syncWindowAspectRatio()
                }
            }
            .ignoresSafeArea()
    }

    @MainActor
    private func syncWindowAspectRatio() {
        guard usesFullUI,
              let windowAspectController,
              let url = viewModel.currentPlayURL,
              let player = coordinator.playerLayer?.player else { return }
        let mediaKey = "\(viewModel.currentRoom.roomId)|\(url.absoluteString)"
        windowAspectController.updateVideoNaturalSize(player.naturalSize, mediaKey: mediaKey)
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

    /// 是否应展示加载层（缓冲或初次加载）。
    func shouldShowStreamLoading(viewModel: RoomInfoViewModel) -> Bool {
        // 已进入实际渲染态后,只在用户主动 seek 时再现 —— 直播流 KSPlayer.state 长期停留
        // 在 .buffering 是常态,不能以此判定"加载中",否则 overlay 永不消失。
        if viewModel.hasObservedPlaybackProgress {
            return coordinator.playerLayer?.player.playbackState == .seeking
        }
        return isInitialStreamLoading(viewModel: viewModel)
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
            let topInset = usesFullUI ? MacPlayerChrome.inset + MacPlayerChrome.controlSize : 0
            let config = danmuConfig(for: max(0, containerSize.height - topInset), index: settings.danmuAreaIndex)
            let danmuSize = CGSize(width: containerSize.width, height: config.height)
            let overlay = DanmuView(
                coordinator: viewModel.danmuCoordinator,
                usesBitmapRendering: usesFullUI,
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

                Group {
                    if usesFullUI {
                        let overlayY = config.position == .bottom ? containerSize.height - config.height : topInset
                        MacDanmakuAvoidanceOverlay(
                            overlay: overlay,
                            coordinator: coordinator,
                            settings: settings,
                            roomID: viewModel.currentRoom.id,
                            playbackURL: viewModel.currentPlayURL,
                            showsVideo: viewModel.displayState == .playing,
                            window: playerWindow,
                            containerSize: containerSize,
                            overlayRect: CGRect(origin: CGPoint(x: 0, y: overlayY), size: danmuSize)
                        )
                    } else {
                        overlay
                    }
                }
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

private struct MacDanmakuAvoidanceOverlay: View {
    var overlay: DanmuView
    @ObservedObject var coordinator: KSVideoPlayer.Coordinator
    let settings: DanmuSettingModel
    let roomID: String
    let playbackURL: URL?
    let showsVideo: Bool
    let window: NSWindow?
    let containerSize: CGSize
    let overlayRect: CGRect
    @Environment(\.macPlayerAcceptsCommands) private var acceptsCommands
    private var avoidanceMode: DanmakuAvoidanceMode { settings.avoidanceMode }
    @State private var avoidance = DanmakuSmartAvoidanceController()
    @State private var windowIsOnScreen = false
    @State private var windowIsKey = false
    @State private var applicationIsActive = false
    @State private var windowHasSheet = false

    private var playerLayer: KSPlayerLayer? {
        guard let playbackURL, let layer = coordinator.playerLayer else { return nil }
        #if canImport(KSPlayer)
        guard layer.url == playbackURL else { return nil }
        #endif
        return layer
    }

    private var input: DanmakuAvoidanceInput? {
        guard avoidanceMode != .off, windowIsOnScreen, showsVideo,
              let player = playerLayer?.player, player.isPlaying else { return nil }
        let canSampleVision = applicationIsActive && windowIsKey && NSApp.keyWindow === window
            && window?.screen === NSScreen.screens.first
            && !windowHasSheet && window?.attachedSheet == nil && acceptsCommands
        let mode: DanmakuAvoidanceMode = avoidanceMode == .personPriority && !canSampleVision
            ? .centerClearance : avoidanceMode
        let displayMode: DanmakuVideoDisplayMode
        #if canImport(KSPlayer)
        switch player.contentMode {
        case .scaleAspectFill: displayMode = .fill
        case .scaleToFill: displayMode = .stretch
        default: displayMode = .fit
        }
        #else
        displayMode = .fit
        #endif
        return DanmakuAvoidanceInput(
            mode: mode,
            showDanmu: true,
            isActivelyLocallyVisible: true,
            mediaID: playbackURL.map { "\(roomID)/\($0.absoluteString)" },
            videoSize: player.naturalSize,
            containerSize: containerSize,
            displayMode: displayMode
        )
    }

    var body: some View {
        let configuration = input
        var overlay = overlay
        if let configuration {
            overlay.protectedZones = DanmakuVideoGeometry.convertVideoZones(
                avoidance.zones(for: configuration),
                danmakuRectInPlayer: overlayRect
            )
        }
        return overlay
            .onChange(of: avoidanceMode, initial: true) { updateWindowActivity() }
            .onChange(of: window) { updateWindowActivity() }
            .onReceive(windowActivityNotifications) { notification in
                if let eventWindow = notification.object as? NSWindow, eventWindow !== window { return }
                updateWindowActivity(for: notification.name)
            }
            .onChange(of: configuration, initial: true) { syncAvoidance() }
            .onChange(of: configuration == nil ? nil : playerLayer.map(ObjectIdentifier.init)) {
                syncAvoidance()
            }
            #if canImport(KSPlayer)
            .onReceive(playbackProgress) { _ in
                // KSPlayer may change the decoded dimensions without changing its playback state.
                syncAvoidance()
            }
            #endif
            .onDisappear { stopAvoidance() }
    }

    #if canImport(KSPlayer)
    private var playbackProgress: AnyPublisher<Int, Never> {
        guard avoidanceMode != .off, windowIsOnScreen else { return Empty().eraseToAnyPublisher() }
        return coordinator.timemodel.$currentTime.dropFirst().eraseToAnyPublisher()
    }
    #endif

    private var windowActivityNotifications: Publishers.MergeMany<NotificationCenter.Publisher> {
        guard avoidanceMode != .off, let window else { return Publishers.MergeMany([]) }
        let center = NotificationCenter.default
        let windowNames: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.willMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
            NSWindow.willBeginSheetNotification,
            NSWindow.didEndSheetNotification,
        ]
        return Publishers.MergeMany(
            windowNames.map { center.publisher(for: $0, object: window) } + [
                center.publisher(for: NSApplication.didBecomeActiveNotification, object: NSApp),
                center.publisher(for: NSApplication.willResignActiveNotification, object: NSApp),
                center.publisher(for: NSApplication.didChangeScreenParametersNotification, object: NSApp),
            ]
        )
    }

    private func updateWindowActivity(for notification: Notification.Name? = nil) {
        guard avoidanceMode != .off else {
            stopAvoidance()
            return
        }
        switch notification {
        case NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification:
            stopAvoidance()
            return
        case NSWindow.willBeginSheetNotification:
            windowHasSheet = true
        case NSWindow.didEndSheetNotification:
            windowHasSheet = false
        case NSApplication.willResignActiveNotification:
            applicationIsActive = false
        case NSApplication.didBecomeActiveNotification:
            applicationIsActive = true
        case nil:
            applicationIsActive = NSApp.isActive
            windowHasSheet = window?.attachedSheet != nil
        default:
            break
        }
        windowIsOnScreen = window?.isVisible == true && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
        windowIsKey = notification != NSWindow.didResignKeyNotification && window?.isKeyWindow == true
        syncAvoidance()
    }

    private func syncAvoidance() {
        guard let input else {
            MacDanmakuVisionBudget.release(avoidance)
            avoidance.stop()
            return
        }
        if input.mode == .personPriority {
            MacDanmakuVisionBudget.acquire(avoidance, with: input, layer: playerLayer)
        } else {
            MacDanmakuVisionBudget.release(avoidance)
        }
        avoidance.update(input, playerLayer: playerLayer)
    }

    private func stopAvoidance() {
        windowIsOnScreen = false
        MacDanmakuVisionBudget.release(avoidance)
        avoidance.stop()
    }
}

@MainActor
private enum MacDanmakuVisionBudget {
    private static weak var owner: DanmakuSmartAvoidanceController?
    private static weak var ownerLayer: KSPlayerLayer?
    private static var centerFallback: DanmakuAvoidanceInput?

    static func acquire(_ controller: DanmakuSmartAvoidanceController, with input: DanmakuAvoidanceInput,
                        layer: KSPlayerLayer?) {
        // AppKit identifies the key window. Handoff also stops the previous sampler
        // synchronously if SwiftUI delivers the two surfaces' updates out of order.
        if let previous = owner, previous !== controller, let centerFallback {
            previous.update(centerFallback, playerLayer: ownerLayer)
        }
        owner = controller
        ownerLayer = layer
        centerFallback = DanmakuAvoidanceInput(
            mode: .centerClearance, showDanmu: input.showDanmu,
            isActivelyLocallyVisible: input.isActivelyLocallyVisible,
            mediaID: input.mediaID, videoSize: input.videoSize,
            containerSize: input.containerSize, displayMode: input.displayMode
        )
    }

    static func release(_ controller: DanmakuSmartAvoidanceController) {
        guard owner === controller else { return }
        owner = nil
        ownerLayer = nil
        centerFallback = nil
    }
}

// MARK: - 直播加载指示

/// macOS 直播流加载层:细圆弧 + 数字/单位分体网速,无背景片,贴在视频画面上。
/// 网速订阅 KSPlayer 自带的 `DynamicInfo.networkSpeed`(@Published)。
struct MacStreamLoadingOverlay: View {
    let dynamicInfo: DynamicInfo?
    let stage: PlaybackStartupStage

    var body: some View {
        VStack(spacing: 14) {
            ArcSpinner(size: 34, lineWidth: 1.5).tint(.white)
            VStack(spacing: 6) {
                Text(stage.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                if let info = dynamicInfo {
                    MacStreamSpeedText(info: info)
                }
            }
        }
        .padding(.horizontal, 20)
        .shadow(color: .black.opacity(0.45), radius: 8, x: 0, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stage.title)
    }
}

private struct MacStreamSpeedText: View {
    @ObservedObject var info: DynamicInfo

    var body: some View {
        if info.networkSpeed > 0 {
            let (value, unit) = SpeedFormatter.split(bytesPerSecond: Int64(info.networkSpeed))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .light, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: value)
                Text(unit)
                    .font(.system(size: 11, weight: .medium))
                    .tracking(0.5)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }
}

private struct MacPlayerRecoveryNoticeBanner: View {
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
            .accessibilityLabel(notice.title)
    }
}

struct PlayerWindowReferenceView: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> WindowReferenceView {
        WindowReferenceView(window: $window)
    }

    func updateNSView(_ nsView: WindowReferenceView, context: Context) {}
}

final class WindowReferenceView: NSView {
    @Binding var windowBinding: NSWindow?

    init(window: Binding<NSWindow?>) {
        _windowBinding = window
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowBinding = self.window
    }
}

// MARK: - 共享组件

/// 网速格式化:返回 (数字, 单位) 拆分,以便分别排版。
enum SpeedFormatter {
    static func split(bytesPerSecond: Int64) -> (value: String, unit: String) {
        let bps = max(bytesPerSecond, 0)
        let kb = Double(bps) / 1024.0
        if kb < 1024 {
            return (String(format: "%.0f", kb), "KB/s")
        }
        return (String(format: "%.1f", kb / 1024.0), "MB/s")
    }
}

#Preview {
    RoomPlayerView(room: LiveModel(
        userName: "测试主播",
        roomTitle: "测试直播间",
        roomCover: "",
        userHeadImg: "",
        liveType: .placeholder,
        liveState: "live",
        userId: "",
        roomId: "12345",
        liveWatchedCount: "1.2万"
    ), usesFullUI: false)
    .frame(width: 800, height: 600)
}
