import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

extension LiveDetailPlayerView {
    /// Only a vertically compact phone layout needs to hide the information panel.
    var isIPhoneLandscape: Bool {
        verticalSizeClass == .compact
    }

    var usesExpandedLayout: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    var supportsEntryLoading: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
            && horizontalSizeClass == .compact && verticalSizeClass == .regular
            && !isFullscreen && !viewModel.isOnDemand
            && viewModel.currentRoom.liveState != LiveState.video.rawValue
    }

    /// iPad windows use an in-place action even when narrow; phone rotation
    /// remains available outside the expanded layout.
    var usesInPlaceFullscreen: Bool {
        usesExpandedLayout || windowContext?.window?.traitCollection.userInterfaceIdiom == .pad
    }

    /// Orientation policy remains phone-specific; layout does not depend on idiom.
    var usesPhoneOrientationPolicy: Bool {
        windowContext?.window?.traitCollection.userInterfaceIdiom == .phone
    }

    var currentPlaybackError: Error? {
        viewModel.playError
    }

    private var playbackErrorTitle: String {
        if !viewModel.currentRoom.isDirectStreamRoom, currentPlaybackError?.isAuthRequired == true {
            let platformName = LiveParseTools.getLivePlatformName(viewModel.currentRoom.liveType)
            return "播放失败-请登录\(platformName)账号"
        }
        return "播放失败"
    }

    private var playbackErrorMessage: String {
        if let error = currentPlaybackError {
            if viewModel.currentRoom.isDirectStreamRoom, !(error is LiveParseError) {
                return "无法播放这条直链，请检查播放地址和网络连接。"
            }
            return error.liveParseMessage
        }
        return viewModel.playErrorMessage ?? "播放失败"
    }

    private var shouldShowPlatformLoginPrompt: Bool {
        currentPlaybackError?.showsLoginAction == true && viewModel.loginPluginID != nil
    }

    private var legacyPlayerGestureMask: GestureMask {
        #if canImport(KSPlayer)
        if #available(iOS 18.0, *) {
            return .subviews
        }
        #endif
        return .all
    }

    // MARK: - Player canvas

    func playerCanvas(in geometry: GeometryProxy) -> some View {
        let isLandscape = geometry.size.width > geometry.size.height
        let entryEligible = supportsEntryLoading && !isLandscape
        let entryActive = entryEligible && loadingPhase != .finished
        let waitsForEntrySize = entryActive && loadingPhase == .waitingForSize
        let entryExpansionRatio = entryActive ? loadingPhase.expandingAspectRatio : nil
        let expandsEntryDetails = entryExpansionRatio != nil
        let playback = portraitPlayback
        let hasEntryPlayback = playback.hasProgress
        let defersEntryError = waitsForEntrySize || expandsEntryDetails
        let showsEntryCover = entryActive && (waitsForEntrySize || !hasEntryPlayback)
            && (!playback.hasFailed || defersEntryError)
        let showsFullEntryCover = waitsForEntrySize || (usesVerticalMode && !expandsEntryDetails)
        let entryReady = loadingPhase == .resolvedLayout && hasEntryPlayback
        let usesPortraitRoomSwitcher = usesPhoneOrientationPolicy && usesVerticalMode
            && !isFullscreen && !isLandscape
        let landscapeLayout = isFullscreen && isLandscape ? LandscapePlayerLayout(
            geometry: geometry, window: windowContext?.window, direction: layoutDirection
        ) : nil
        let streamAvailable = viewModel.currentPlayURL != nil && currentPlaybackError == nil
            && viewModel.playErrorMessage == nil && viewModel.displayState != .streamerOffline
        let canShowRoomBanner = landscapeLayout != nil && !viewModel.isOnDemand
        let bannerCandidate = canShowRoomBanner && streamAvailable ? viewModel.currentRoom.id : nil
        // 竖屏直播模式下隐藏信息面板，让播放器占满全屏
        let showInfoPanel = !waitsForEntrySize && !isFullscreen
            && (!usesVerticalMode || expandsEntryDetails)
        let usesRoomSwitcherSheet = showInfoPanel || usesPortraitRoomSwitcher
        let allowsPlayerSwipe = self.allowsPlayerSwipe
        let allowsDrawerSwipe = allowsPlayerSwipe && isFullscreen && !usesVerticalMode && !viewModel.isOnDemand
            && !showsEntryCover && !playback.hasFailed && viewModel.displayState != .streamerOffline
        let guideChannel = viewModel.currentRoom.playlistChannel
        let infoWidth: CGFloat = guideChannel == nil ? 400 : min(360, max(340, geometry.size.width * 0.34))
        let showsSidePanel = showInfoPanel && usesExpandedLayout && (isLandscape || guideChannel != nil)
            && geometry.size.width >= infoWidth + 320

        // 计算播放器宽度
        let playerWidth: CGFloat = {
            let baseWidth = geometry.size.width
            if usesVerticalMode {
                return baseWidth // 竖屏直播占满宽度
            } else if showsSidePanel {
                return baseWidth - infoWidth
            } else {
                return baseWidth
            }
        }()

        // 扩展布局保留既有高度规则；紧凑布局随真实媒体比例调整。
        let playerHeight: CGFloat = {
            if let entryExpansionRatio {
                return playerWidth / entryExpansionRatio
            }
            if usesVerticalMode || isFullscreen {
                return geometry.size.height // 竖屏直播占满高度
            } else if usesExpandedLayout {
                // iPad 保持原逻辑
                if showInfoPanel {
                    if showsSidePanel {
                        return geometry.size.height // 展开侧栏时占满可用高度
                    } else {
                        return playerWidth / 16 * 9 // iPad 竖屏保持 16:9
                    }
                } else {
                    return geometry.size.height // 全屏模式占满高度
                }
            } else {
                return playerWidth / streamAspectRatio
            }
        }()

        let entrySizeHandler: (@MainActor (CGSize) -> Void)?
        if waitsForEntrySize {
            entrySizeHandler = resolveEntryVideoSize
        } else {
            entrySizeHandler = nil
        }
        let playerSurface = PlayerContentView(
            playerCoordinator: playbackCoordinator,
            playerModel: playbackModel,
            isVerticalLiveMode: verticalModeBinding,
            videoAspectRatio: aspectRatioBinding,
            showsPortraitRoomSwitcher: usesPortraitRoomSwitcher,
            keepsPortraitLayoutWhileDetecting: preservesPortraitLayout,
            declaredOrientation: streamOrientation,
            pendingLoadingRoom: pendingLoadingRoom,
            isCoveredByEntryLoading: showsEntryCover,
            onEntryVideoSize: entrySizeHandler,
            blocksPageSwipe: blocksPageSwipeBinding
        )
        let fittedPlayer = playerSurface
            .id("stable_player")
            .environment(viewModel)
            .frame(
                width: playerWidth,
                height: playerHeight
            )
            .overlay(alignment: usesPortraitRoomSwitcher ? .top : .center) {
                if showInfoPanel || usesPortraitRoomSwitcher, let roomSwitchToast = roomConfirmation {
                    roomSwitchConfirmation(for: roomSwitchToast)
                        .padding(.top, usesPortraitRoomSwitcher
                            ? PlayerChrome.inset + PlayerChrome.controlSize + 12 : 0)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // 新画面手势桥接未启用的系统或内核，保留原有播放器手势处理。
            .simultaneousGesture(
                DragGesture(minimumDistance: 1).onChanged { _ in },
                including: legacyPlayerGestureMask
            )
            .allowsHitTesting(!showsEntryCover)
            .accessibilityHidden(showsEntryCover)

        let page = ZStack(alignment: .topLeading) {
            // 模糊背景
            backgroundView

            // 主播已下播视图
            if !defersEntryError && viewModel.displayState == .streamerOffline {
                AppEmptyStateView(
                    icon: .tvOff, tone: .neutral, surface: .darkMedia,
                    title: viewModel.currentRoom.isDirectStreamRoom ? String(localized: "直链不可用") : String(localized: "主播已下播"),
                    message: viewModel.currentRoom.userName
                ) {
                    Button { dismiss() } label: {
                        Text("返回")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 24)
                            .frame(height: 40)
                            .playerGlass(in: Capsule(), interactive: true)
                            .frame(minWidth: 108, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .background(Color.black.opacity(0.45).ignoresSafeArea())
                .zIndex(100)
            }
            // 错误视图 - 当播放出错时显示
            else if !defersEntryError && playback.hasFailed {
                ErrorView(
                    title: playbackErrorTitle,
                    message: playbackErrorMessage,
                    errorCode: nil,
                    detailMessage: currentPlaybackError?.liveParseDetail,
                    curlCommand: currentPlaybackError?.liveParseCurl,
                    showDismiss: true,
                    showRetry: true,
                    showLoginButton: shouldShowPlatformLoginPrompt,
                    showDetailButton: currentPlaybackError?.liveParseDetail?.isEmpty == false,
                    onDismiss: {
                        dismiss()
                    },
                    onRetry: retryPlayback,
                    onLogin: shouldShowPlatformLoginPrompt ? {
                        requestPlaybackLogin()
                    } : nil
                )
                .zIndex(100)
            } else {
                fittedPlayer

                // 信息面板 - 根据布局动态显示/隐藏
                if showInfoPanel {
                    if showsSidePanel {
                        // iPad 横屏：右侧面板
                        informationArea()
                        .frame(width: infoWidth)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .offset(x: geometry.size.width - infoWidth, y: 0)
                    } else {
                        // Only the chat scrolls under the home indicator. Keep the player and
                        // inline room switcher in the original safe-area coordinate space.
                        let chatBottom = viewModel.showsInlineRoomSwitcher || guideChannel != nil ? 0 : geometry.safeAreaInsets.bottom
                        informationArea(chatBottomInset: chatBottom)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.top, playerHeight)
                            .ignoresSafeArea(.container, edges: chatBottom > 0 ? .bottom : [])
                            .transition(expandsEntryDetails ? entryInformationTransition : .identity)
                            .allowsHitTesting(!expandsEntryDetails)
                            .accessibilityHidden(expandsEntryDetails)
                    }
                }
            }
        }

        let pageWithEntryCover = page.overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if showsEntryCover {
                    entryLoadingCover(geometry: geometry, playerHeight: playerHeight, fullscreen: showsFullEntryCover)
                        .allowsHitTesting(false)
                        .transition(accessibilityReduceMotion ? .identity : PlayerLoadingScreen.transition)
                    PlayerBackButton { dismiss() }
                        .padding(PlayerChrome.inset)
                        .transition(accessibilityReduceMotion ? .identity : PlayerLoadingScreen.transition)
                }
            }
            .animation(accessibilityReduceMotion || showsEntryCover ? nil : PlayerLoadingScreen.fade, value: showsEntryCover)
        }

        let openDrawerSwipe: ((CGPoint, UIWindow) -> PlayerPanAction?)? = if allowsDrawerSwipe {
            { start, window in drawerSwipeAction(start: start, in: window, geometry: geometry) }
        } else {
            nil
        }
        let interactivePage = pageWithEntryCover.modifier(PortraitRoomPager(
            enabled: allowsPlayerSwipe && usesVerticalMode && !isLandscape && !isFullscreen
                && !viewModel.isOnDemand && !defersEntryError && !playback.hasFailed,
            openDrawerSwipe: openDrawerSwipe,
            viewportWidth: geometry.size.width,
            viewportHeight: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom,
            availableHeight: geometry.size.height,
            playback: playback,
            loadingDiagnostics: { PlayerLoadingDiagnostics(viewModel: viewModel, layer: playbackCoordinator.playerLayer) },
            currentPlayback: { portraitPlayback },
            source: selectedRoomSource,
            adjacentRoom: adjacentPortraitRoom,
            canLoadMore: { category.pages?.hasMore == true },
            loadNextRoom: loadNextPortraitRoom,
            switchRoom: switchPortraitRoom,
            reportStartupFailure: reportPortraitRoomStartupFailure,
            showBoundary: showPortraitRoomBoundary
        ))
        .allowsHitTesting(!drawerPresented && !sheetPresented && !guidePresented)
        .accessibilityHidden(drawerPresented || sheetPresented || guidePresented)
        .overlay {
            let showsPortraitBackdrop = self.showsPortraitBackdrop
            roomSwitcherOverlay(
                showsPortraitBackdrop: showsPortraitBackdrop,
                showsDrawer: !showsPortraitBackdrop && drawerPresented && !showInfoPanel && !usesPortraitRoomSwitcher,
                geometry: geometry
            )
        }
        .overlay {
            if guidePresented, let guideChannel {
                PlaylistGuideDrawer(model: .init(channel: guideChannel), configure: configureGuide) {
                    guidePresented = false
                }
                .id(guideChannel)
                .transition(.opacity)
            }
        }
        .sheet(item: $editingGuide) { PlaylistGuideEditorSheet(instance: $0) }
        .environment(\.playlistGuidePresented, $guidePresented)
        .animation(accessibilityReduceMotion ? nil : .snappy(duration: 0.24), value: guidePresented)
        .modifier(PlayerBackSwipe(
            enabled: allowsPlayerSwipe,
            width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
            exitsFullscreen: isFullscreen,
            revealsRoomList: presentsOverRoomList && !isFullscreen,
            onReturn: finishSwipeReturn
        ))

        return interactivePage.environment(
            \.roomSwitcherPresentation,
            usesRoomSwitcherSheet ? sheetPresentation
                : drawerPresentation.animation(roomSwitcherDrawerAnimation)
        )
        .environment(\.landscapePlayerLayout, landscapeLayout)
        .environment(\.playerOrientationAction, PlayerOrientationAction(
            roomID: viewModel.currentRoom.id,
            playerID: ObjectIdentifier(viewModel),
            contextID: windowContext.map(ObjectIdentifier.init),
            windowID: windowContext?.window.map(ObjectIdentifier.init),
            perform: requestPhoneOrientation
        ))
        .environment(\.presentsPlayerPanelsAsSheets, !isLandscape)
        .environment(\.playerShowsRoomBanner, showsRoomBanner)
        .defersSystemGestures(on: landscapeLayout?.defersSystemGestures == true && streamAvailable
            && !drawerPresented ? .all : [])
        .task(id: waitsForEntrySize) {
            guard waitsForEntrySize else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard !Task.isCancelled else { return }
            expandEntryDetails()
        }
        .onChange(of: entryEligible, initial: true) { _, eligible in
            if !eligible { finishEntry() }
        }
        .onChange(of: playback.hasFailed, initial: true) { _, failed in
            guard entryActive, failed else { return }
            if waitsForEntrySize {
                expandEntryDetails()
            } else if loadingPhase == .resolvedLayout {
                finishEntry()
            }
        }
        .onChange(of: entryReady) { _, ready in
            if ready {
                finishEntry()
            }
        }
        .onChange(of: bannerCandidate, initial: true) { _, roomID in
            if let roomID, roomID != previousBannerRoomID {
                showRoomBanner(for: roomID)
            } else if !canShowRoomBanner || (roomID == nil && previousBannerRoomID != viewModel.currentRoom.id) {
                cancelRoomBanner()
            }
        }
        .onChange(of: usesRoomSwitcherSheet) { _, usesSheet in
            if usesSheet {
                drawerPresented = false
            } else {
                sheetPresented = false
            }
        }
        .onChange(of: isLandscape) { _, _ in
            guidePresented = false
            closeFullscreenRoomSwitchers()
        }
    }

    private var entryInformationTransition: AnyTransition {
        accessibilityReduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity)
    }

    private func entryLoadingCover(geometry: GeometryProxy, playerHeight: CGFloat, fullscreen: Bool) -> some View {
        let diagnostics = PlayerLoadingDiagnostics(viewModel: viewModel, layer: playbackCoordinator.playerLayer)
        return PlayerEntryLoadingViewport(
            room: viewModel.currentRoom, diagnostics: diagnostics, size: geometry.size,
            safeArea: geometry.safeAreaInsets, playerHeight: playerHeight, detailProgress: fullscreen ? 0 : 1
        )
    }

    var portraitPlayback: PortraitRoomPager.Playback {
        .init(
            room: viewModel.currentRoom,
            hasProgress: viewModel.hasPlaybackProgress(for: playbackCoordinator.playerLayer?.url),
            hasFailed: viewModel.playError != nil || viewModel.playErrorMessage != nil
                || viewModel.displayState == .streamerOffline
        )
    }

    // MARK: - Background

    private var backgroundView: some View {
        BlurredBackgroundView(imageURL: viewModel.currentRoom.userHeadImg, liveType: viewModel.currentRoom.liveType)
            .edgesIgnoringSafeArea(.all)
    }

    // MARK: - Layouts

    /// 全屏播放器布局（iPhone 横屏 或 iPad 全屏）
    private var fullscreenPlayerLayout: some View {
        PlayerContentView(
            playerCoordinator: playbackCoordinator,
            playerModel: playbackModel,
            isVerticalLiveMode: verticalModeBinding,
            videoAspectRatio: aspectRatioBinding
        )
            .id("stable_player") // 关键：所有布局使用相同的 id
            .environment(viewModel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .edgesIgnoringSafeArea(.all)
    }

    /// iPad 横屏布局（左右分栏）
    private var iPadLandscapeLayout: some View {
        HStack(spacing: 0) {
            // 左侧：播放器
            PlayerContentView(
                playerCoordinator: playbackCoordinator,
                playerModel: playbackModel,
                isVerticalLiveMode: verticalModeBinding,
                videoAspectRatio: aspectRatioBinding
            )
                .id("stable_player") // 关键：所有布局使用相同的 id
                .environment(viewModel)
                .frame(maxWidth: .infinity)

            informationArea()
                .frame(width: 400)
        }
    }

    /// 竖屏布局（上下排列）
    private var portraitLayout: some View {
        VStack(spacing: 0) {
            // 播放器容器
            PlayerContentView(
                playerCoordinator: playbackCoordinator,
                playerModel: playbackModel,
                isVerticalLiveMode: verticalModeBinding,
                videoAspectRatio: aspectRatioBinding
            )
                .id("stable_player") // 关键：所有布局使用相同的 id
                .environment(viewModel)
                .frame(maxWidth: .infinity)

            informationArea()
        }
    }
}
