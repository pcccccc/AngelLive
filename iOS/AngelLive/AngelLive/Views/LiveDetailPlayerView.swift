import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import Combine

struct LiveDetailPlayerView: View {
    enum EntryPhase: Equatable {
        case waitingForSize
        case expandingDetails(aspectRatio: CGFloat)
        case resolvedLayout
        case finished

        var expandingAspectRatio: CGFloat? {
            guard case let .expandingDetails(aspectRatio) = self else { return nil }
            return aspectRatio
        }
    }

    @State var viewModel: RoomInfoViewModel
    let category: RoomSwitcherCategory
    let presentsOverRoomList: Bool
    let onRouteOnDemandRoom: ((LiveModel) -> Void)?
    @Environment(\.dismiss) var dismiss
    @Environment(\.appWindowContext) var windowContext
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.layoutDirection) var layoutDirection
    @Environment(HistoryModel.self) private var historyModel
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion

    /// 全局播放器 coordinator，在整个 DetailPlayerView 生命周期中保持
    @StateObject private var playerCoordinator = KSVideoPlayer.Coordinator()
    /// 稳定的播放器模型，避免随视图重建
    @StateObject private var playerModel = KSVideoPlayerModel(title: "", config: KSVideoPlayer.Coordinator(), options: KSOptions(), url: nil)
    @StateObject private var playbackSession = KSPlayerPlaybackSession(
        role: .primary,
        supportedGlobalCapabilities: [.audioFocus, .nowPlaying, .pictureInPicture, .remoteCommands],
        allowsAudioMixing: true
    )

    @State private var entryPhase = EntryPhase.waitingForSize
    @State private var declaredOrientation: HostContentOrientation?
    @State private var transientOrientationRequest: UUID?

    /// Fullscreen intent is independent of whether the scene accepts a rotation request.
    @State private var isIPadFullscreen: Bool = false

    /// 播放画面与信息区共用已确认的媒体比例，避免独立高度反馈滞后。
    @State private var videoAspectRatio: CGFloat = 16.0 / 9.0

    /// 是否为竖屏直播模式
    @State private var isVerticalLiveMode: Bool = false
    /// 用户主动控制竖屏清屏状态，不随播放器的自动隐藏或播放状态改变。
    @State private var verticalLiveControlsVisible = true
    @State private var verticalLiveControlPopupPresented = false
    @State private var playerContentBlocksSwipe = false

    var isFullscreen: Bool {
        isIPhoneLandscape || isIPadFullscreen
    }

    /// 进入后台前是否处于 iPhone 横屏全屏（用于回前台时保留用户主动触发的横屏）
    @State private var wasLandscapeBeforeBackground: Bool = false

    /// 用户离开底部时显示“查看最新评论”按钮
    @State private var showJumpToLatest: Bool = false
    /// 触发跳到底部的请求
    @State private var scrollToBottomRequest: Bool = false

    @State private var isRoomSwitcherPresented = false
    @State private var roomSwitcherOrientation: UIInterfaceOrientation = .unknown
    @State private var isPortraitRoomSwitcherPresented = false
    @State private var portraitRoomSwitcherExpanded = false
    static let roomSwitcherDetent = PresentationDetent.fraction(0.58)
    @State private var pendingPortraitRoom: LiveModel?
    @State private var preferredRoomSource: RoomSwitchSource
    var selectedRoomSource: RoomSwitchSource { category.resolve(preferredRoomSource) }
    @State private var switchingRoom: LiveModel?
    @State private var failedRoomID: String?
    @State private var roomSwitchFailureMessage: String?
    @State private var roomSwitchTask: Task<Void, Never>?
    @State private var roomSwitchRequestID: UUID?
    @State private var portraitSwitchRoomID: String?
    @State private var switcherHistoryRooms: [LiveModel]?
    @State private var roomSwitchToast: LiveModel?
    @State private var roomBannerID: String?
    @State private var lastBannerRoomID: String?
    @State private var roomBannerTask: Task<Void, Never>?
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @Environment(\.presentToast) private var presentToast

    init(
        viewModel: RoomInfoViewModel,
        category: RoomSwitcherCategory = .init(),
        entryRoomSource: RoomSwitchSource? = nil,
        presentsOverRoomList: Bool = false,
        onRouteOnDemandRoom: ((LiveModel) -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.category = category
        self.presentsOverRoomList = presentsOverRoomList
        self.onRouteOnDemandRoom = onRouteOnDemandRoom
        let orientation = PlatformHostBehavior.declaredOrientation(for: viewModel.currentRoom)
        _declaredOrientation = State(initialValue: orientation)
        _isVerticalLiveMode = State(initialValue: orientation == .portrait)
        _entryPhase = State(initialValue: orientation == nil ? .waitingForSize : .resolvedLayout)
        _preferredRoomSource = State(initialValue: category.resolve(entryRoomSource ?? .category))
    }

    // MARK: - Body

    var body: some View {
        let canvas = GeometryReader { geometry in playerCanvas(in: geometry) }
            .background {
                RoomSwitcherOrientationReader(orientation: $roomSwitcherOrientation)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        let presentation = canvas.onChange(of: roomSwitcherOrientation) { previous, current in
            if previous != .unknown, current != .unknown, !(previous.isLandscape && current.isLandscape) {
                closeFullscreenRoomSwitchers()
            }
        }
        .roomPlayerSheet(
            isPresented: $isPortraitRoomSwitcherPresented, initialDetent: Self.roomSwitcherDetent,
            selection: Binding(get: { portraitRoomSwitcherExpanded ? .large : Self.roomSwitcherDetent },
                               set: { portraitRoomSwitcherExpanded = $0 == .large }),
            onDismiss: switchToPendingPortraitRoom
        ) {
            portraitRoomSwitcherSheet
        }
        .environment(\.isIPadFullscreen, $isIPadFullscreen)
        .environment(\.playerSurfaceIsActive, playbackSession.owns(.audioFocus))
        .environment(\.playerIsFullscreen, isFullscreen)
        .environment(\.playerUsesExpandedLayout, usesExpandedLayout)
        .environment(\.playerUsesInPlaceFullscreen, usesInPlaceFullscreen)
        .onChange(of: usesInPlaceFullscreen) { _, usesInPlace in
            if !usesInPlace { isIPadFullscreen = false }
        }
        .onChange(of: usesExpandedLayout) { _, isExpanded in
            // Entering an expanded phone layout restores details. Fullscreen
            // choices within that layout and in iPad windows remain in place.
            if isExpanded, usesPhoneOrientationPolicy {
                isIPadFullscreen = false
            }
        }
        .onChange(of: verticalSizeClass) { oldValue, newValue in
            if !usesInPlaceFullscreen, oldValue == .compact, newValue == .regular {
                isIPadFullscreen = false
            }
        }
        .onChange(of: isFullscreen || isVerticalLiveMode) { _, usesOverlay in
            if !usesOverlay { isRoomSwitcherPresented = false }
        }
        .environment(\.verticalLiveControlsVisible, $verticalLiveControlsVisible)
        .environment(\.verticalLiveControlPopupPresented, $verticalLiveControlPopupPresented)
        .preference(key: LiveRoomFullscreenPreference.self, value: viewModel.isOnDemand ? nil : isFullscreen)

        let observedPlayback = presentation.onChange(of: viewModel.currentRoom.id) { _, _ in
            let orientation = PlatformHostBehavior.declaredOrientation(for: viewModel.currentRoom)
            if orientation != declaredOrientation {
                declaredOrientation = orientation
                isVerticalLiveMode = PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
                    declaredOrientation: orientation,
                    isPortraitVideo: false,
                    usesExpandedLayout: usesExpandedLayout,
                    hasLandscapeLayout: isFullscreen
                )
                applyEntryOrientation()
            } else if orientation != nil {
                applyEntryOrientation()
            }
            verticalLiveControlsVisible = true
            verticalLiveControlPopupPresented = false
            showJumpToLatest = false
        }
        .onChange(of: portraitPlayback) { _, playback in
            if portraitSwitchRoomID == playback.room.id, playback.hasProgress || playback.hasFailed {
                portraitSwitchRoomID = nil
            }
        }
        .onChange(of: selectedRoomSource) { _, source in
            // Recording each switch changes MRU order. Keep the list and swipes on
            // the same sequence until the user selects a different source.
            switcherHistoryRooms = source == .history ? historyModel.watchList : nil
        }
        .task(id: roomSwitchToast) {
            guard roomSwitchToast != nil else { return }
            try? await Task.sleep(for: .milliseconds(1850))
            guard !Task.isCancelled else { return }
            withAnimation(accessibilityReduceMotion ? nil : .easeOut(duration: 0.22)) {
                roomSwitchToast = nil
            }
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            Logger.debug("[PlayerFlow] Detail scenePhase -> \(newPhase)", category: .player)
            switch newPhase {
            case .active:
                viewModel.resumeDanmuUpdatesIfNeeded()
                // iPhone：进后台前是横屏全屏（用户主动触发），回前台时保留横屏，
                // 否则会被设备姿态/系统重新查询 supportedInterfaceOrientations 扳回竖屏。
                if usesPhoneOrientationPolicy && wasLandscapeBeforeBackground {
                    wasLandscapeBeforeBackground = false
                    reassertLandscapeOrientation()
                }
            case .background:
                viewModel.pauseDanmuUpdatesForBackground()
                // 只在「从活跃态离开」时记录:回前台路径是 background→inactive→active,
                // 若在 inactive 也记录会被回程的 inactive 用已翻回竖屏的值覆盖,导致保留失效。
                if oldPhase == .active && usesPhoneOrientationPolicy {
                    wasLandscapeBeforeBackground = isIPhoneLandscape
                }
            case .inactive:
                // 系统弹窗会短暂进入 inactive；保留横屏记录，但不要取消弹幕翻译。
                if oldPhase == .active && usesPhoneOrientationPolicy {
                    wasLandscapeBeforeBackground = isIPhoneLandscape
                }
            @unknown default:
                break
            }
        }
        .onChange(of: windowContext?.window, initial: true) { _, window in
            guard window?.traitCollection.userInterfaceIdiom == .phone else { return }
            applyEntryOrientation()
        }
        .onChange(of: isVerticalLiveMode) { _, isVertical in
            // 竖向直播锁定竖屏，切回普通画幅时恢复自由旋转。
            if usesPhoneOrientationPolicy, declaredOrientation == nil {
                KSOptions.supportedInterfaceOrientations = isVertical ? .portrait : .allButUpsideDown
                if let rootVC = windowContext?.hostViewController {
                    rootVC.setNeedsUpdateOfSupportedInterfaceOrientations()
                }
            }
        }
        .onChange(of: viewModel.isPlaying) { _, isPlaying in
            NowPlayingManager.updatePlaybackState(
                isPlaying: isPlaying,
                surfaceID: playbackSession.surfaceID
            )
        }
        .onChange(of: playerCoordinator.state) { _, _ in
            playbackSession.attach(playerLayer: playerCoordinator.playerLayer)
        }
        .onChange(of: playbackSession.owns(.pictureInPicture)) {
            viewModel.updateAutoPictureInPicture()
        }
        .onChange(of: category.isAvailable) { _, _ in
            preferredRoomSource = selectedRoomSource
        }

        observedPlayback.task {
            await viewModel.loadPlayURL()
        }
        .onAppear {
            if selectedRoomSource == .history, switcherHistoryRooms == nil {
                switcherHistoryRooms = historyModel.watchList
            }
            playbackSession.activate()
            playbackSession.attach(playerLayer: playerCoordinator.playerLayer)
            viewModel.playbackSurfaceID = playbackSession.surfaceID
            // 添加观看历史记录
            historyModel.addHistory(room: viewModel.currentRoom)
            // 设置 Now Playing 信息(占位;真正稳定的写入在 RoomInfoViewModel 的 readyToPlay 回调里补写)。
            // 远程控制命令(播放/暂停等)由 KSPlayer 的 registerRemoteControll 统一注册,此处不再重复注册。
            NowPlayingManager.update(
                room: viewModel.currentRoom,
                isPlaying: false,
                surfaceID: playbackSession.surfaceID
            )
        }
        .onDisappear {
            transientOrientationRequest = nil
            pendingPortraitRoom = nil
            roomSwitchTask?.cancel()
            roomSwitchRequestID = nil
            portraitSwitchRoomID = nil
            cancelRoomBanner()
            viewModel.subtitlePlayback.stop()
            viewModel.endPlaybackDiagnostics()
            SupportDiagnosticsService.shared.recordAction(
                .closedRoom,
                context: SupportDiagnosticActionContext.room(
                    viewModel.currentRoom.playbackDiagnosticRoom,
                    additional: ["playerKernel": String(viewModel.selectedPlayerKernel.rawValue)]
                )
            )
            Logger.debug("[PlayerFlow] Detail onDisappear, kernel=\(viewModel.selectedPlayerKernel.rawValue)", category: .player)
            // 清除 Now Playing 信息(远程控制命令由 KSPlayer 在 stop() 时自行注销)
            NowPlayingManager.clear(surfaceID: playbackSession.surfaceID)
            // 退出时沿用 representable 的拆除路径，立即清空 layer 并避免重复 stop。
            playerCoordinator.resetPlayer()
            playbackSession.invalidate()
            viewModel.playbackSurfaceID = nil
            restorePortraitOrientationOnExit()
        }
        .roomPlayerSheet(item: $authenticationRecoveryRequest) { request in
            NavigationStack {
                PlatformAccountLoginView(recoveryPluginIDs: request.pluginIDs)
            }
        }
        // 画质面板点击「登录后可用」档位：复用登录恢复 sheet
        .onChange(of: viewModel.pendingLoginRequest?.id) { _, _ in
            guard let request = viewModel.pendingLoginRequest else { return }
            viewModel.clearQualityNotice()
            authenticationRecoveryRequest = request
        }
        .onChange(of: viewModel.lockedQualityNotice) { _, notice in
            guard let notice else { return }
            viewModel.clearQualityNotice()
            presentToast(ToastValue(icon: Image(systemName: "lock.fill"), message: notice))
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: PlayerSettingModel.mixWithOtherAudioDidChangeNotification,
                object: UserDefaults.shared
            )
            .receive(on: RunLoop.main)
        ) { _ in
            viewModel.updateAutoPictureInPicture()
            // The manager clears its information when audio mixing is enabled.
            NowPlayingManager.update(
                room: viewModel.currentRoom,
                isPlaying: viewModel.isPlaying,
                surfaceID: playbackSession.surfaceID
            )
        }
        // 当前平台登录状态变化后重新取流，让被锁定的画质解锁
        .onReceive(
            NotificationCenter.default.publisher(for: .platformSessionMetadataDidChange)
                .receive(on: RunLoop.main)
                .compactMap { $0.object as? String }
        ) { pluginId in
            guard pluginId == currentPluginID else { return }
            if currentPlaybackError != nil {
                retryPlayback()
            } else {
                viewModel.refreshPlayback()
            }
        }
        .modifier(RoomPlayerSheetHost(viewModel: viewModel))
    }

    // MARK: - Player canvas

    // 保留 @State 的私有声明和延迟初始化，跨文件直接读取当前值或原始绑定。
    var loadingPhase: EntryPhase { entryPhase }
    func finishEntry() { entryPhase = .finished }

    var orientationRequestID: UUID? {
        get { transientOrientationRequest }
        nonmutating set { transientOrientationRequest = newValue }
    }

    var playbackCoordinator: KSVideoPlayer.Coordinator { playerCoordinator }
    var playbackModel: KSVideoPlayerModel { playerModel }
    var streamOrientation: HostContentOrientation? { declaredOrientation }
    var usesVerticalMode: Bool { isVerticalLiveMode }
    var streamAspectRatio: CGFloat { videoAspectRatio }
    var verticalModeBinding: Binding<Bool> { $isVerticalLiveMode }
    var aspectRatioBinding: Binding<CGFloat> { $videoAspectRatio }
    var blocksPageSwipeBinding: Binding<Bool> { $playerContentBlocksSwipe }

    var allowsPlayerSwipe: Bool {
        scenePhase == .active && !playerModel.isLocked && !playerContentBlocksSwipe
            && !verticalLiveControlPopupPresented && !isRoomSwitcherPresented && !isPortraitRoomSwitcherPresented
            && pendingPortraitRoom == nil && authenticationRecoveryRequest == nil
    }

    func requestPlaybackLogin() {
        authenticationRecoveryRequest = viewModel.loginRequestForPlaybackError()
    }

    private var currentPluginID: String? {
        viewModel.loginPluginID
    }

    func retryPlayback() {
        viewModel.retryPlayback {
            // Retain the playback surface and its system controls, detach only the failed engine.
            playbackSession.attach(playerLayer: nil)
            playerCoordinator.resetPlayer()
            playerCoordinator.state = .initialized
            playerModel.url = nil
            playerModel.options = KSOptions()
        }
    }

    func resolveEntryVideoSize(_ size: CGSize) {
        guard entryPhase == .waitingForSize, supportsEntryLoading else { return }
        if portraitPlayback.hasFailed {
            expandEntryDetails()
        } else if size.width < size.height {
            isVerticalLiveMode = true
            entryPhase = .resolvedLayout
        } else {
            expandEntryDetails(aspectRatio: size.width / size.height)
        }
    }

    func expandEntryDetails(aspectRatio: CGFloat = 16.0 / 9.0) {
        guard entryPhase == .waitingForSize, supportsEntryLoading else { return }
        let animation: Animation? = accessibilityReduceMotion ? nil : Animation.spring(
            response: PortraitPlayerSpring.response, dampingFraction: PortraitPlayerSpring.dampingRatio
        ).logicallyComplete(after: 0.4)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            entryPhase = .expandingDetails(aspectRatio: aspectRatio)
        } completion: {
            guard entryPhase.expandingAspectRatio != nil else { return }
            entryPhase = portraitPlayback.hasFailed ? .finished : .resolvedLayout
        }
    }

    func finishSwipeReturn() {
        if isFullscreen {
            closeFullscreenRoomSwitchers()
            isIPadFullscreen = false
            if !usesInPlaceFullscreen {
                requestPhoneOrientation(.portrait)
            }
            return
        }

        dismiss()
    }

    // MARK: - 播放器下方信息区

    private var clearChatAction: (() -> Void)? {
        guard viewModel.supportsDanmu else { return nil }
        return { clearChat() }
    }

    func informationArea(chatBottomInset: CGFloat = 0) -> some View {
        VStack(spacing: 0) {
            StreamerInfoView()
                .modifier(RoomHeaderSheetVisibility())
                .padding(.bottom, 20)

            RoomActionDock(
                room: viewModel.currentRoom,
                onOpenSwitcher: viewModel.showsInlineRoomSwitcher ? nil : { isPortraitRoomSwitcherPresented = true },
                onClearChat: clearChatAction,
                onJumpToLatestChat: showJumpToLatest ? { scrollToBottomRequest = true } : nil
            )
            .modifier(RoomHeaderSheetVisibility())
            if viewModel.showsInlineRoomSwitcher {
                RoomSwitcherPanel(
                    content: roomSwitcherContent,
                    selectedSource: $preferredRoomSource,
                    onSelect: { switchRoom($0, showsConfirmation: true) },
                    onDismiss: nil
                )
            } else {
                LiveRoomChatList(
                    viewModel: viewModel,
                    safeBottom: chatBottomInset,
                    showJumpToLatest: $showJumpToLatest,
                    scrollToBottomRequest: $scrollToBottomRequest
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(viewModel.currentRoom.id)
            }
        }
        .environment(viewModel)
        .environment(\.colorScheme, .dark)
    }

    private func clearChat() {
        withAnimation {
            viewModel.danmuMessages.removeAll()
            showJumpToLatest = false
        }
    }

    // MARK: - Room switcher

    var drawerPresented: Bool {
        get { isRoomSwitcherPresented }
        nonmutating set { isRoomSwitcherPresented = newValue }
    }

    var sheetPresented: Bool {
        get { isPortraitRoomSwitcherPresented }
        nonmutating set { isPortraitRoomSwitcherPresented = newValue }
    }

    var switcherOrientation: UIInterfaceOrientation { roomSwitcherOrientation }
    var showsPortraitBackdrop: Bool { isPortraitRoomSwitcherPresented && !portraitRoomSwitcherExpanded }
    var drawerPresentation: Binding<Bool> { $isRoomSwitcherPresented }
    var sheetPresentation: Binding<Bool> { $isPortraitRoomSwitcherPresented }
    var roomSourceSelection: Binding<RoomSwitchSource> { $preferredRoomSource }
    var preservesPortraitLayout: Bool { portraitSwitchRoomID == viewModel.currentRoom.id }
    var pendingLoadingRoom: LiveModel? { portraitSwitchRoomID == nil ? switchingRoom : nil }
    var roomConfirmation: LiveModel? { roomSwitchToast }
    var showsRoomBanner: Bool { roomBannerID == viewModel.currentRoom.id }
    var previousBannerRoomID: String? { lastBannerRoomID }

    var roomSwitcherContent: RoomSwitcherListContent {
        RoomSwitcherListContent(
            player: viewModel,
            favorites: favoriteModel,
            history: historyModel,
            category: category,
            historySnapshot: $switcherHistoryRooms,
            switchingRoom: $switchingRoom,
            failedRoomID: $failedRoomID,
            failureMessage: $roomSwitchFailureMessage
        )
    }

    func adjacentPortraitRoom(
        _ direction: RoomSwitchCandidates.Direction, to room: LiveModel
    ) -> LiveModel? {
        RoomSwitchCandidates.adjacentRoom(
            direction, for: selectedRoomSource, currentRoom: room,
            favorites: favoriteModel.liveRoomList,
            history: selectedRoomSource == .history
                ? RoomSwitcherListContent.historyRooms(historyModel.watchList, preserving: switcherHistoryRooms) : [],
            category: category.rooms,
            includesOnDemand: true
        )
    }

    func showPortraitRoomBoundary(_ direction: RoomSwitchCandidates.Direction) {
        presentToast(ToastValue(
            icon: Image(systemName: "info.circle"),
            message: direction == .previous ? "已经是第一个" : "已经是最后一个"
        ))
    }

    func reportPortraitRoomStartupFailure(_ room: LiveModel) {
        let message = viewModel.playErrorMessage ?? viewModel.playError?.localizedDescription ?? "主播已下播"
        failedRoomID = room.id
        roomSwitchFailureMessage = message
        presentToast(ToastValue(icon: Image(systemName: "exclamationmark.circle"), message: message))
    }

    func selectPortraitRoom(_ room: LiveModel) {
        guard isPortraitRoomSwitcherPresented else { return }
        pendingPortraitRoom = room
        isPortraitRoomSwitcherPresented = false
    }

    private func switchToPendingPortraitRoom() {
        portraitRoomSwitcherExpanded = false
        guard let room = pendingPortraitRoom else { return }
        pendingPortraitRoom = nil
        switchRoom(room, showsConfirmation: true)
    }

    func closeFullscreenRoomSwitchers() {
        isRoomSwitcherPresented = false
        isPortraitRoomSwitcherPresented = false
    }

    func switchRoom(
        _ room: LiveModel,
        showsConfirmation: Bool,
        portraitCompletion: ((Bool) -> Void)? = nil
    ) {
        if portraitCompletion == nil, room == viewModel.currentRoom || switchingRoom == room { return }
        if !room.isDirectStreamRoom, let onRouteOnDemandRoom,
           VodRouting.declaresVod(room) || ShortDramaRouting.isShortDrama(room) {
            roomSwitchTask?.cancel()
            portraitCompletion?(true)
            onRouteOnDemandRoom(room)
            return
        }
        // Subsequent room selections are owned by the existing switch loading paths.
        entryPhase = .finished
        let previousTask = roomSwitchTask
        previousTask?.cancel()
        cancelRoomBanner()
        let requestID = UUID()
        roomSwitchRequestID = requestID
        switchingRoom = room
        portraitSwitchRoomID = portraitCompletion == nil ? nil : room.id
        failedRoomID = nil
        roomSwitchFailureMessage = nil
        let requestRoomID = room.id

        roomSwitchTask = Task { @MainActor in
            // The active resolver must unwind before a newer swipe may issue a plugin request.
            await previousTask?.value
            guard !Task.isCancelled, roomSwitchRequestID == requestID else { return }
            defer {
                if roomSwitchRequestID == requestID { roomSwitchTask = nil }
            }
            do {
                if room != viewModel.currentRoom {
                    try await viewModel.switchRoom(to: room)
                    try Task.checkCancellation()

                    historyModel.addHistory(room: room)
                    NowPlayingManager.update(
                        room: room,
                        isPlaying: false,
                        surfaceID: playbackSession.surfaceID
                    )
                }
                guard roomSwitchRequestID == requestID else { return }

                switchingRoom = nil
                if portraitSwitchRoomID == room.id, portraitPlayback.hasProgress || portraitPlayback.hasFailed {
                    portraitSwitchRoomID = nil
                }
                if showsConfirmation {
                    withAnimation(accessibilityReduceMotion ? nil : .easeOut(duration: 0.22)) {
                        roomSwitchToast = room
                    }
                    AccessibilityNotification.Announcement("已切换到 \(room.userName.orDash)").post()
                }
                portraitCompletion?(true)
            } catch is CancellationError {
                guard !Task.isCancelled, roomSwitchRequestID == requestID else { return }
                switchingRoom = nil
                portraitSwitchRoomID = nil
                portraitCompletion?(false)
            } catch {
                guard !Task.isCancelled, roomSwitchRequestID == requestID else { return }
                switchingRoom = nil
                portraitSwitchRoomID = nil
                failedRoomID = requestRoomID
                roomSwitchFailureMessage = error.localizedDescription
                if portraitCompletion != nil {
                    presentToast(ToastValue(icon: Image(systemName: "exclamationmark.circle"), message: error.localizedDescription))
                }
                portraitCompletion?(false)
            }
        }
    }

    func showRoomBanner(for roomID: String) {
        cancelRoomBanner()
        lastBannerRoomID = roomID
        roomBannerID = roomID
        roomBannerTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard !Task.isCancelled, roomBannerID == roomID else { return }
            withAnimation(accessibilityReduceMotion ? nil : .easeOut(duration: 0.22)) {
                roomBannerID = nil
            }
            roomBannerTask = nil
        }
    }

    func cancelRoomBanner() {
        roomBannerTask?.cancel()
        roomBannerTask = nil
        roomBannerID = nil
    }
}
