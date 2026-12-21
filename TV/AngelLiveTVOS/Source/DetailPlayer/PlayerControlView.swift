//
//  PlayerControlView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2023/12/27.
//

import SwiftUI
import AVFoundation
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
#if DEBUG
import os
#endif

enum PlayControlFocusableField: Hashable {
    case playPause
    case refresh
    case favorite
    case playQuality
    case danmu
    case listContent(Int)
    case list
    case left
    case right
    case danmuSetting
    case settings
    case progress
    case reveal
}

enum PlayControlTopField: Hashable {
    case section(Int)
    case list(Int)
}

private struct TVRelatedRoomSection: Identifiable {
    let id: Int
    let title: LocalizedStringKey
    let rooms: [LiveModel]
}

struct PlayerControlView: View {

    @Environment(RoomInfoViewModel.self) var roomInfoViewModel
    @Environment(AppState.self) var appViewModel
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @State var sectionList: [LiveModel] = []
    @State var selectIndex = 0
    @State private var relatedSections: [TVRelatedRoomSection] = []
    @State private var relatedRoomsRequest: UUID?
    @State private var showStatisticsPanel = false
    @State private var showQualityPanel = false
    @State private var qualityLoginReturnTarget: TVQualitySelectionPanel.QualityIdentity?
    @State private var settingsPage: TVLivePlayerSettingsPanel.Page?
    @State private var settingsReturnFocus: TVLivePlayerSettingsPanel.Item?
    @State private var hideGeneration = UUID()
    @State private var showSubtitleLanguages = false
    @State private var languageSheetDismissal = 0
    @State private var subtitleActivationID = UUID()
    @State private var subtitleFocusGeneration = UUID()
    @State private var suppressHiddenFocusActivation = false
    @State private var pendingVisibleFocusAfterReveal: PlayControlFocusableField?
    @State private var showVolumeHUD = false
    @State private var volumeHUDHideTask: Task<Void, Never>?
    @State private var timeline = KSRoomSeekTimeline()
    @State private var focusBeforeProgress: PlayControlFocusableField = .playPause
    @StateObject private var systemVolumeObserver = TVSystemVolumeObserver()

    @FocusState var state: PlayControlFocusableField?
    @FocusState var topState: PlayControlTopField?
    @FocusState var showDanmuSetting: Bool

    @ObservedObject var playerCoordinator: KSVideoPlayer.Coordinator
    let showsRoomBanner: Bool
    let sleepTimer: TVPlaybackSleepTimer?
    let accountRecoveryIsActive: Bool
    let onSetSleepTimer: (Int) -> Void
    let onBottomControlVisibilityChange: (Bool) -> Void
    let onRouteOnDemandRoom: (LiveModel) -> Void
    @Binding var aspectMode: TVPlayerAspectMode
    let onPanelVisibilityChange: (Bool) -> Void

    private static let fullUIDanmakuHintFont = UIFont.systemFont(ofSize: 24, weight: .semibold)
    private static let fullUIDanmakuHintHorizontalInset: CGFloat = 24
    #if DEBUG
    private static let navigationLog = OSLog(
        subsystem: Bundle.main.bundleIdentifier ?? "AngelLiveTVOS",
        category: "PlayerNavigation"
    )
    #endif

    private func topTabLabel(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, usesFullUI ? 0 : 22)
            .padding(.vertical, usesFullUI ? 0 : 8)
            .contentShape(Capsule())
    }


    private var controlLayers: some View {
        let roomInfoModel = roomInfoViewModel
        return ZStack {
            if showsFullUIBottomControls {
                TVPlayerScrim(topOpacity: roomInfoViewModel.isOnDemand ? 0.65 : 0.68)
                    .transition(.opacity.animation(visibilityAnimation))
            }
            if usesFullUI && (settingsPage != nil || showStatisticsPanel || showQualityPanel) {
                TVFullUISurface.drawerScrim
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    .zIndex(4)
            }
            if !usesFullUI, roomInfoViewModel.showControl && !roomInfoViewModel.showTop {
                // 遮罩独立贴住画面底边；按钮仍遵循原有安全区和焦点布局。
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.1), .black.opacity(0.5), .black],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 150)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if usesFullUI && roomInfoViewModel.showTop {
                fullUIRelatedRoomsDrawer
                    .transition(.tvBottomDrawerTransition(reduceMotion: reduceMotion))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            } else if roomInfoViewModel.showTop {
                VStack {
                    VStack(spacing: usesFullUI ? 32 : 105) {
                        // FullUI uses the same capsule clearance as the bottom controls.
                        HStack {
                            Spacer()
                            HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 12) {
                                if showsFavoriteTopTab {
                                    Button(action: {}) {
                                        topTabLabel("收藏")
                                    }
                                    .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                                 isFocused: topState == .section(0), shape: .capsule))
                                    .focused($topState, equals: .section(0))
                                }
                                Button(action: {}) {
                                    topTabLabel("历史")
                                }
                                .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                             isFocused: topState == .section(1), shape: .capsule))
                                .focused($topState, equals: .section(1))
                                if roomInfoModel.roomType == .live {
                                    Button(action: {}) {
                                        topTabLabel("分区")
                                    }
                                    .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                                 isFocused: topState == .section(2), shape: .capsule))
                                    .focused($topState, equals: .section(2))
                                }
                            }
                            .modifier(TVFullUIPlayerControlGroupModifier(enabled: usesFullUI,
                                                                        legacyInsets: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)))
                            Spacer()
                        }
                        .foregroundColor(.white)
                        .frame(height: usesFullUI ? TVFullUIPlayerControlMetrics.height + 2 * TVFullUIPlayerControlMetrics.inset : 55)
                        .focusSection()
                        .onChange(of: topState) { oldValue, newValue in
                            switch newValue {
                                case .section(let index):
                                    changeList(index)
                                default:
                                    break
                            }
                        }
                        
                        // FullUI keeps the card row at its intrinsic height so its
                        // title and focus growth are not compressed by the old shelf.
                        ScrollView(.horizontal) {
                            if usesFullUI {
                                LazyHStack(alignment: .top) {
                                    relatedRoomCards
                                }
                                .padding()
                            } else {
                                LazyHGrid(rows: [GridItem(.flexible())]) {
                                    relatedRoomCards
                                }
                                .padding()
                            }
                        }
                        .padding([.leading, .trailing], 55)
                        .padding(.top, usesFullUI ? 0 : 65)
                        .fixedSize(horizontal: false, vertical: usesFullUI)
                        .scrollClipDisabled()
                        .focusSection()
                        
                        if !usesFullUI {
                            Spacer()
                        }
                    }
                    .padding(.top, usesFullUI ? TVFullUIPlayerControlMetrics.screenInset : 0)
                    .padding(.bottom, usesFullUI ? 32 : 0)
                    .background(.black.opacity(0.6))
                    .frame(width: usesFullUI ? nil : 1920,
                           height: usesFullUI ? nil : 390)
                    .padding(.top, usesFullUI ? 0 : 30)
                    .transition(.move(edge: .top))
                    
                    Spacer()
                }
            }else {
                let showsTips = roomInfoViewModel.showTips && (!usesFullUI || (!hasOpenPanel && !showsFullUIBottomControls))
                VStack {
                    HStack {
                        Spacer()
                        VStack {
                            Spacer()
                                .frame(height: usesFullUI ? TVFullUILayout.verticalSafeArea : 15)
                            Text(usesFullUI ? "按下键查看关联房间" : "下滑切换直播间")
                                .foregroundStyle(.white)
                            Image(systemName: "chevron.compact.down")
                                .foregroundStyle(.white)
                        }
                        .shimmering(active: !usesFullUI || (showsTips && scenePhase == .active && !reduceMotion))
                        Spacer()
                    }
                    Spacer()
                }
                .opacity(showsTips ? 1 : 0)
//可以放个播放按钮
                if !usesFullUI, roomInfoModel.showDanmuSettingView == true {
                    GeometryReader { geometry in
                        HStack {
                            Spacer()
                            DanmuSettingMainView(showDanmuView: _showDanmuSetting)
                                .environment(appViewModel)
                                .frame(width: geometry.size.width / 2 - 100, height: geometry.size.height)
                                .padding([.leading, .trailing], 50)
                                .background(.thinMaterial)
                                .focused($state, equals: .danmuSetting)
                        }
                    }
                }

                if usesFullUI, let settingsPage {
                    GeometryReader { geometry in
                        TVLivePlayerSettingsPanel(
                            page: settingsPage, returnsFrom: settingsReturnFocus,
                            sleepTimer: sleepTimer, onSetSleepTimer: onSetSleepTimer,
                            onOpen: { page in
                                withAnimation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)) {
                                    self.settingsPage = page
                                }
                            },
                            languageSheetDismissal: languageSheetDismissal,
                            onStatistics: showStatisticsAction,
                            onFavorite: toggleFullUIFavorite,
                            onChooseLanguage: {
                                subtitleActivationID = roomInfoViewModel.subtitlePlayback.activationID
                                showSubtitleLanguages = true
                            },
                            onClose: closeSettingsPage,
                            aspectMode: $aspectMode
                        )
                        .tvPlayerPanelFrame(in: geometry.size)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .transition(panelTransition)
                    }
                    .zIndex(5)
                }

                if showStatisticsPanel {
                    GeometryReader { geometry in
                        HStack {
                            Spacer()
                            TVPlayerStatisticsPanel(
                                playerCoordinator: playerCoordinator,
                                qualityTitle: usesFullUI ? roomInfoViewModel.fullUIQualityTitle : roomInfoViewModel.currentPlayQualityString,
                                streamURL: roomInfoViewModel.currentPlayURL
                            ) {
                                hideStatisticsPanel()
                            }
                            .tvPlayerPanelFrame(in: geometry.size, clampsHeight: usesFullUI)
                            .transition(usesFullUI ? panelTransition : .move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .zIndex(5)
                }

                if showQualityPanel {
                    GeometryReader { geometry in
                        HStack {
                            Spacer()
                            TVQualitySelectionPanel(
                                accountRecoveryIsActive: fullUIAccountRecoveryIsActive,
                                loginReturnQuality: $qualityLoginReturnTarget,
                                onSelect: { cdnIndex, urlIndex in
                                    let result = roomInfoViewModel.selectPlaybackQuality(cdnIndex: cdnIndex, urlIndex: urlIndex)
                                    guard result == .accepted || !usesFullUI else { return result }
                                    hideQualityPanel()
                                    guard !usesFullUI else { return result }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                        if playerCoordinator.playerLayer?.player.isPlaying ?? false == false {
                                            playerCoordinator.playerLayer?.play()
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                                                roomInfoViewModel.showControlView = false
                                            }
                                        }
                                    }
                                    return result
                                },
                                onClose: {
                                    hideQualityPanel()
                                }
                            )
                            .tvPlayerPanelFrame(in: geometry.size, clampsHeight: usesFullUI)
                            .transition(usesFullUI ? panelTransition : .move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .zIndex(5)
                }

                if shouldShowHiddenControlAnchors {
                    hiddenControlAnchorOverlay
                        .zIndex(1)
                }

                if showVolumeHUD {
                    VStack {
                        Spacer().frame(height: 90)
                        volumeHUDView
                            .transition(.move(edge: .top).combined(with: .opacity))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .zIndex(6)
                }

                if usesFullUI {
                    fullUIDanmakuHint
                        .zIndex(7)
                } else if let hint = roomInfoViewModel.danmuStatusHint {
                    VStack {
                        Spacer()
                        HStack {
                            danmuHintBubble(text: hint)
                                .transition(.move(edge: .leading).combined(with: .opacity))
                            Spacer()
                        }
                    }
                    // 左下角,抬到底部控制带(高 150)之上;左边距与播放控制胶囊左缘对齐
                    // (HStack 起点 0 + 隐藏聚焦按钮 40 + spacing 15 ≈ 55)
                    .padding(.leading, 55)
                    .padding(.bottom, 170)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .zIndex(7)
                }

                if showsFullUIBottomControls {
                    fullUIControls
                } else if !usesFullUI, roomInfoViewModel.showControl {
                    VStack {
                        ZStack {
                            HStack {
                                Text("\(roomInfoViewModel.currentRoom.userName) - \(usesFullUI ? RoomTitleTranslationService.shared.displayTitle(for: roomInfoViewModel.currentRoom.roomTitle) : roomInfoViewModel.currentRoom.roomTitle)")
                                    .roomTitleTranslationTask(
                                        roomInfoViewModel.currentRoom.roomTitle,
                                        enabled: usesFullUI
                                    )
                                    .font(.title3)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.leading, usesFullUI ? TVFullUIPlayerControlMetrics.screenInset : 15)
                                    .foregroundStyle(.white)
                                Spacer()
                            }
                            .background {
                                LinearGradient(colors: [
                                    .black,
                                    .black.opacity(0.5),
                                    .black.opacity(0.1),
                                    .clear,
                                    .clear,
                                    .clear,
                                    .clear,
                                    .clear,
                                ], startPoint: .top, endPoint: .bottom)
                                .frame(height: 150)
                            }
                            .frame(height: 150)
                        }
                        Spacer()
                        HStack(alignment: .center, spacing: 15) {

                            if !usesFullUI {
                            Button(action: {}, label: {

                            })
                            .padding(.leading, -80)
                            .clipShape(.circle)
                            .frame(width: 40, height: 40)
                            .focused($state, equals: .left)
                            }

                        VStack {
                            HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 0) {
                                Button(action: {
                                    guard ensureControlVisible() else { return }
                                    roomInfoViewModel.togglePlayPause()
                                }, label: {
                                    Image(systemName: roomInfoViewModel.userPaused ? "play.fill" : "pause.fill")
                                        .font(.system(size: 30, weight: .bold))
                                        .foregroundColor(.white)
                                        .frame(width: 40, height: 40)
                                })
                                .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                             isFocused: state == .playPause, shape: .circle, legacyShape: .circle))
                                .contextMenu(menuItems: {
                                    Button {
                                        showStatisticsAction()
                                    } label: {
                                        Label("视频信息统计", systemImage: "chart.bar.xaxis")
                                    }
                                })
                                .focused($state, equals: .playPause)

                                Button(action: {
                                    refreshAction()
                                }, label: {
                                    Image(systemName: "arrow.trianglehead.2.counterclockwise")
                                        .foregroundColor(.white)
                                        .font(.system(size: 30, weight: .bold))
                                        .frame(width: 40, height: 40)
                                })
                                .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                             isFocused: state == .refresh, shape: .circle, legacyShape: .circle))
                                .focused($state, equals: .refresh)

                                Button(action: {
                                    favoriteBtnAction()
                                }, label: {
                                    if roomInfoModel.currentRoomLikeLoading {
                                        ProgressView()
                                            .scaleEffect(0.6)
                                            .frame(width: 40, height: 40)
                                    }else {
                                        Image(systemName: "heart.fill")
                                            .foregroundColor(roomInfoModel.currentRoomIsLiked ? .red : .white)
                                            .font(.system(size: 30, weight: .bold))
                                            .frame(width: 40, height: 40)
                                            .padding(.top, usesFullUI ? 0 : 3)
                                    }
                                })
                                .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                             isFocused: state == .favorite, shape: .circle, legacyShape: .circle))
                                .focused($state, equals: .favorite)
                                .changeEffect(
                                    .spray(origin: UnitPoint(x: 0.25, y: 0.5)) {
                                        Image(systemName:roomInfoModel.currentRoomIsLiked ? "heart.fill" : "heart.slash.fill" )
                                        .foregroundStyle(.red)
                                    }, value: roomInfoModel.currentRoomIsLiked)
                            }
                            .modifier(TVFullUIPlayerControlGroupModifier(enabled: usesFullUI,
                                                                        legacyInsets: EdgeInsets(top: 10, leading: 5, bottom: 10, trailing: 5)))

                            if !usesFullUI {
                            Button(action: /*@START_MENU_TOKEN@*/{}/*@END_MENU_TOKEN@*/, label: {
                                Text("")
                                    .frame(width: 150, height: 40)
                            })
                            .focused($state, equals: .list)
                            .opacity(0.01)
                            }
                        }
                        .padding(.top, usesFullUI ? 0 : 60)
                       
                        Spacer()
                        VStack {
                            HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 0) {
                                if roomInfoViewModel.showControl {
                                    Button {
                                        showQualityAction()
                                    } label: {
                                        qualityLabel()
                                    }
                                    .focused($state, equals: .playQuality)
                                    .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                                 isFocused: state == .playQuality, shape: .capsule,
                                                                                 legacyShape: .capsule, legacyHeight: 60))
                                } else {
                                    Button(action: {
                                        roomInfoViewModel.showControl = true
                                    }, label: {
                                        qualityLabel()
                                    })
                                    .focused($state, equals: .playQuality)
                                    .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                                 isFocused: state == .playQuality, shape: .capsule,
                                                                                 legacyShape: .capsule, legacyHeight: 60))
                                }
                                if roomInfoViewModel.supportsDanmu {
                                    if !usesFullUI {
                                    Text("")
                                        .frame(width: 15)
                                    }

                                    Button(action: {
                                        guard ensureControlVisible() else { return }
                                        roomInfoModel.showDanmuSettingView = true
                                        roomInfoModel.showControl = false
                                        showDanmuSetting = true
                                        state = .danmuSetting
                                    }, label: {
                                        Image("icon-danmu-setting-focus")
                                            .resizable()
                                            .frame(width: 40, height: 40)
                                    })
                                    .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                                 isFocused: state == .danmuSetting, shape: .circle, legacyShape: .circle))
                                    .focused($state, equals: .danmuSetting)

                                    Button(action: {
                                        danmuAction()
                                    }, label: {
                                        Image(appViewModel.danmuSettingsViewModel.showDanmu ? "icon-danmu-open-focus" : "icon-danmu-close-focus")
                                            .resizable()
                                            .frame(width: 40, height: 40)
                                    })
                                    .modifier(TVFullUIPlayerControlButtonModifier(enabled: usesFullUI,
                                                                                 isFocused: state == .danmu, shape: .circle, legacyShape: .circle))
                                    .focused($state, equals: .danmu)
                                }
                            }
                            .modifier(TVFullUIPlayerControlGroupModifier(enabled: usesFullUI,
                                                                        legacyInsets: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 0)))

                            if !usesFullUI {
                            Button(action: /*@START_MENU_TOKEN@*/{}/*@END_MENU_TOKEN@*/, label: {
                                Text("")
                                    .frame(width: 150, height: 40)
                            })
                            .focused($state, equals: .list)
                            .opacity(0.01)
                            }
                        }
                        .padding(.top, usesFullUI ? 0 : 60)
                        
                        if !usesFullUI {
                        Button(action: {}, label: {
                            
                        })
                        .padding(.trailing, -80)
                        .clipShape(.circle)
                        .frame(width: 40, height: 40)
                        .focused($state, equals: .right)
                        }
                    }
                    .frame(height: usesFullUI ? TVFullUIPlayerControlMetrics.height + 2 * TVFullUIPlayerControlMetrics.inset : 150)
                    .padding(.horizontal, usesFullUI ? TVFullUIPlayerControlMetrics.screenInset : 0)
                    .padding(.bottom, usesFullUI ? TVFullUIPlayerControlMetrics.screenInset : 0)
                    }
                    .environment(\.colorScheme, .dark)
                    .focusSection()
                    .transition(.opacity)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if usesFullUI && !roomInfoViewModel.isOnDemand && !hasOpenPanel {
                if showsFullUIBottomControls {
                    TVLivePlayerControlHeader(
                        room: roomInfoViewModel.currentRoom,
                        translatesTitle: !roomInfoViewModel.isTVUIAuditFixture
                    )
                    .transition(.opacity.animation(visibilityAnimation))
                } else if showsRoomBanner && !roomInfoViewModel.showToast {
                    fullUIRoomBanner
                }
            }
        }
    }

    var body: some View {
        controlLayers
        .onAppear {
            Logger.debug("[VolumeHUD] PlayerControlView appeared, initial volume=\(systemVolumeObserver.volume)", category: .ui)
            guard !usesFullUI || (!showQualityPanel && !accountRecoveryIsActive) else { return }
            roomInfoViewModel.showControl = true
            restoreControlFocus()
        }
        .onChange(of: showsFullUIBottomControls, initial: true) { _, visible in
            guard usesFullUI else { return }
            onBottomControlVisibilityChange(visible)
            if !visible { timeline.cancelScrubbing() }
        }
        .onChange(of: hasOpenPanel || timeline.target != nil, initial: true) { _, visible in
            if usesFullUI {
                if visible { relatedRoomsRequest = nil }
                onPanelVisibilityChange(visible)
            }
        }
        .task(id: relatedRoomsRequest) { [request = relatedRoomsRequest] in
            guard usesFullUI, let request else { return }
            await openRelatedRoomsDrawer(request: request)
        }
        .task(id: roomInfoViewModel.showTop) {
            guard usesFullUI, roomInfoViewModel.showTop else { return }
            await Task.yield()
            guard !Task.isCancelled, roomInfoViewModel.showTop, topState == nil else { return }
            topState = .section(selectIndex)
        }
        .onChange(of: roomInfoViewModel.showTop) { _, isOpen in
            guard usesFullUI, !isOpen else { return }
            if roomInfoViewModel.showControl { restoreControlFocus() }
            else { restoreHiddenControlFocus() }
        }
        .onChange(of: timeline.target != nil) { _, _ in hideGeneration = UUID() }
        .onChange(of: roomInfoViewModel.currentPlayURL) { if usesFullUI { timeline.reset() } }
        .onChange(of: roomInfoViewModel.currentRoom.id) {
            if usesFullUI {
                relatedRoomsRequest = nil
                timeline.reset()
            }
        }
        .task(id: showsFullUIBottomControls && roomInfoViewModel.isOnDemand ? roomInfoViewModel.currentPlayURL : nil) {
            guard showsFullUIBottomControls, roomInfoViewModel.isOnDemand, roomInfoViewModel.currentPlayURL != nil else { return }
            while !Task.isCancelled {
                timeline.sample(currentTimelineLayer)
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        .onDisappear {
            if usesFullUI {
                relatedRoomsRequest = nil
                timeline.reset()
                onPanelVisibilityChange(false)
                onBottomControlVisibilityChange(false)
            }
        }
        .tvFullUIModalPresentation(fullUI: usesFullUI, isPresented: $showSubtitleLanguages, onDismiss: {
            if usesFullUI { languageSheetDismissal += 1 }
        }) {
            LiveSubtitleLanguageSelectionSheet(
                playback: roomInfoViewModel.subtitlePlayback,
                activationID: subtitleActivationID
            )
            .environment(\.tvFullUISubtitlePresentation, usesFullUI)
        }
        .onChange(of: roomInfoViewModel.subtitlePlayback.activationID) { _, _ in
            showSubtitleLanguages = false
        }
        .onChange(of: showSubtitleLanguages) { _, isPresented in
            subtitleFocusGeneration = UUID()
            if isPresented {
                roomInfoViewModel.contolTimer?.invalidate()
                pendingVisibleFocusAfterReveal = nil
                state = nil
            } else if !usesFullUI {
                pendingVisibleFocusAfterReveal = .playPause
                let wasVisible = roomInfoViewModel.showControl
                roomInfoViewModel.showControl = true
                if wasVisible {
                    restoreControlFocus()
                }
            }
        }
        .onDisappear {
            subtitleFocusGeneration = UUID()
            volumeHUDHideTask?.cancel()
            volumeHUDHideTask = nil
        }
        // 订阅 TVSystemVolumeObserver:tick 每次音量回调 +1,触发 HUD
        // 触发条件:音频路由经 Apple TV 控制(HomePod / AirPods / AirPlay 2)。
        // HDMI-CEC 让电视自管音量时,系统不会回传给 App,这是平台限制。
        .onChange(of: systemVolumeObserver.changeTick) { _, _ in
            presentVolumeHUD()
        }
        .onChange(of: showsDanmaku) { _, isEnabled in
            guard roomInfoViewModel.supportsDanmu else { return }
            if isEnabled {
                roomInfoViewModel.getDanmuInfo()
            } else {
                roomInfoViewModel.disConnectSocket()
            }
        }
        .onChange(of: roomInfoViewModel.showControl) { oldValue, isVisible in
            guard !showSubtitleLanguages else {
                roomInfoViewModel.contolTimer?.invalidate()
                return
            }
            if isVisible {
                restoreControlFocus()
            } else {
                pendingVisibleFocusAfterReveal = nil
                restoreHiddenControlFocus()
            }
        }
        .onChange(of: state, { oldValue, newValue in
            guard !showSubtitleLanguages else { return }
            if usesFullUI {
                hideGeneration = UUID()
            } else {
                roomInfoViewModel.controlViewOptionSecond = 5
            }

            if oldValue != .list && oldValue != .reveal && oldValue != .progress
                && isListContentField(oldValue) == false && oldValue != nil {
                roomInfoViewModel.lastOptionState = oldValue
            }

            guard roomInfoViewModel.showTop == false,
                  roomInfoViewModel.showDanmuSettingView == false,
                  showStatisticsPanel == false,
                  showQualityPanel == false,
                  settingsPage == nil else {
                return
            }

            if roomInfoViewModel.showControl == false {
                if suppressHiddenFocusActivation {
                    suppressHiddenFocusActivation = false
                }
                return
            }

            if newValue == .left {
                state = roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
            }else if newValue == .right {
                state = .playPause
            }else if newValue == .list {
                showRelatedRoomsPanel()
            }
        })
        .task(id: canAutoHide ? hideGeneration : nil) {
            guard canAutoHide else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard !Task.isCancelled, canAutoHide else { return }
            hideFullUIControls()
            if !roomInfoViewModel.onceTips { roomInfoViewModel.showTips = true }
        }
        .modifier(TVFullUIPlayPauseModifier(enabled: usesFullUI && !accountRecoveryIsActive, action: toggleFullUIPlayback))
        .modifier(TVPlayerBackCommand(fullUI: usesFullUI, enabled: !fullUIAccountRecoveryIsActive, action: handleBackCommand))
    }

    private var fullUIAccountRecoveryIsActive: Bool { usesFullUI && accountRecoveryIsActive }

    private var hasOpenPanel: Bool {
        roomInfoViewModel.showTop || roomInfoViewModel.showDanmuSettingView || showQualityPanel
            || showStatisticsPanel || settingsPage != nil || showSubtitleLanguages || fullUIAccountRecoveryIsActive
    }

    private var canAutoHide: Bool {
        usesFullUI && roomInfoViewModel.showControl && state != nil && !hasOpenPanel && !voiceOverEnabled
            && roomInfoViewModel.isPlaying && !roomInfoViewModel.userPaused && scenePhase == .active
            && timeline.target == nil && !timeline.isCommitting
    }

    private var showsFullUIBottomControls: Bool {
        usesFullUI && roomInfoViewModel.showControl && !hasOpenPanel
    }

    private var visibilityAnimation: Animation? {
        TVFullUIMotion.playerChrome(reduceMotion: reduceMotion)
    }

    private var panelTransition: AnyTransition {
        .tvRightDrawerTransition(reduceMotion: reduceMotion)
    }

    private var showsFullUIProgress: Bool {
        roomInfoViewModel.isOnDemand && timeline.duration > 0
    }

    private var fullUIControls: some View {
        ZStack {
            VStack(spacing: TVPlayerTimeline.buttonGap) {
                Spacer(minLength: 0)
                if showsFullUIProgress {
                    fullUIProgress
                }
                HStack(spacing: TVFullUIPlayerControlMetrics.spacing) {
                    TVFullUIPlayerControlGroup {
                        liveControl(roomInfoViewModel.userPaused ? "播放" : "暂停",
                                    focus: .playPause, action: toggleFullUIPlayback) {
                            Image(systemName: roomInfoViewModel.userPaused ? "play.fill" : "pause.fill")
                        }
                        liveControl("刷新", focus: .refresh, action: {
                            guard ensureControlVisible() else { return }
                            roomInfoViewModel.refreshPlayback(reportFailure: true)
                        }) {
                            Image(systemName: "arrow.clockwise")
                        }
                        liveControl(roomInfoViewModel.currentRoomIsLiked ? "取消收藏" : "收藏",
                                    focus: .favorite, action: {
                            guard ensureControlVisible() else { return }
                            toggleFullUIFavorite()
                        }) {
                            if roomInfoViewModel.currentRoomLikeLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(state == .favorite ? TVFullUISurface.focusForeground : .white)
                            } else {
                                Image(systemName: roomInfoViewModel.currentRoomIsLiked ? "heart.fill" : "heart")
                                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            }
                        }
                        .accessibilityValue(roomInfoViewModel.currentRoomLikeLoading ? "处理中" : "")
                    }
                    Spacer(minLength: 0)
                    TVFullUIPlayerControlGroup {
                        if roomInfoViewModel.supportsDanmu {
                            fullUIDanmakuButton
                        }
                        Button(action: showQualityAction) {
                            TVPlayerName(name: roomInfoViewModel.fullUIQualityTitle,
                                         font: .systemFont(ofSize: 26, weight: .semibold), maximumWidth: 6 * 26)
                        }
                        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: state == .playQuality,
                                                                     shape: .capsule))
                        .focused($state, equals: .playQuality)
                        .accessibilityLabel("清晰度")
                        .accessibilityValue(roomInfoViewModel.fullUIQualityTitle)
                        liveControl("设置", focus: .settings, action: openSettingsPanel) {
                            Image(systemName: "gearshape")
                        }
                    }
                }
                .frame(height: TVFullUIPlayerControlMetrics.groupHeight)
                .opacity(timeline.target == nil ? 1 : 0)
                .disabled(timeline.target != nil)
                .accessibilityHidden(timeline.target != nil)
                .animation(visibilityAnimation, value: timeline.target == nil)
                .focusSection()
                .onMoveCommand(perform: handleFullUIControlMove)
            }
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let target = timeline.target {
                TVPlayerSeekReadout(time: target, duration: timeline.duration, preview: timeline.preview)
                    .transition(.opacity)
            }
        }
        .defaultFocus($state, resolvedVisibleControlFocus(from: roomInfoViewModel.lastOptionState))
        .environment(\.colorScheme, .dark)
        .transition(.opacity.animation(visibilityAnimation))
    }

    private var fullUIRoomBanner: some View {
        TVLivePlayerRoomIdentity(room: roomInfoViewModel.currentRoom, translatesTitle: !roomInfoViewModel.isTVUIAuditFixture)
            .padding(.leading, 16)
            .padding(.trailing, 24)
            .padding(.vertical, 10)
            .frame(maxWidth: 640, alignment: .leading)
            .tvPlayerGlass(in: Capsule(), interactive: false)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .padding(.top, TVFullUILayout.verticalSafeArea)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    private var fullUIProgress: some View {
        TVRoomTimelineButton(timeline: timeline, focus: $state) {
            if let target = timeline.target { timeline.seek(to: target, on: currentTimelineLayer) }
        }
        .accessibilityHint(timeline.target == nil ? "左右调整进度" : "按下选择键确认，按菜单键取消")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: timeline.seek(to: timeline.elapsed + 15, on: currentTimelineLayer)
            case .decrement: timeline.seek(to: timeline.elapsed - 15, on: currentTimelineLayer)
            @unknown default: break
            }
        }
        .onMoveCommand { direction in
            hideGeneration = UUID()
            switch direction {
            case .left: adjustProgress(by: -15)
            case .right: adjustProgress(by: 15)
            case .down:
                if let target = timeline.target { timeline.seek(to: target, on: currentTimelineLayer) }
                state = focusBeforeProgress
            default: break
            }
        }
    }

    private var currentTimelineLayer: KSPlayerLayer? {
        guard let layer = playerCoordinator.playerLayer, layer.url == roomInfoViewModel.currentPlayURL else { return nil }
        return layer
    }

    private func adjustProgress(by delta: Double) {
        guard currentTimelineLayer != nil else { return }
        timeline.beginScrubbing()
        guard let target = timeline.target else { return }
        let selection = RoomPlaybackResolver.selection(in: roomInfoViewModel.currentRoomPlayArgs,
                                                       cdnIndex: roomInfoViewModel.currentCdnIndex,
                                                       qualityIndex: roomInfoViewModel.currentQualityIndex)
        timeline.updateScrub(to: target + delta, url: roomInfoViewModel.currentPlayURL, quality: selection?.quality)
    }

    private func liveControl(_ label: LocalizedStringKey, focus: PlayControlFocusableField,
                             action: @escaping () -> Void, @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            icon()
                .font(.system(size: 30, weight: .semibold))
                .frame(width: 40, height: 40)
        }
        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: state == focus,
                                                     shape: .circle, isPrimary: focus == .playPause))
        .focused($state, equals: focus)
        .accessibilityLabel(Text(label))
    }

    private var fullUIDanmakuButton: some View {
        let enabled = showsDanmaku
        let status = collapsedDanmakuStatus
        return Button(action: danmuAction) {
            Image(systemName: enabled ? "text.bubble.fill" : "text.bubble")
                .font(.system(size: 30, weight: .semibold))
                .frame(width: 40, height: 40)
                .overlay(alignment: .topTrailing) {
                    if status != nil {
                        Circle().fill(.orange).frame(width: 8, height: 8)
                    }
                }
        }
        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: state == .danmu, shape: .circle))
        .focused($state, equals: .danmu)
        .accessibilityLabel(enabled ? "关闭弹幕" : "开启弹幕")
        .accessibilityValue(status?.title ?? "")
    }

    private var collapsedDanmakuStatus: DanmakuConnectionStatus? {
        guard !roomInfoViewModel.showsFullUIDanmakuHint, let status = roomInfoViewModel.fullUIDanmakuStatus,
              status == .failed || status == .reconnecting else { return nil }
        return status
    }

    private var fullUIDanmakuHintTitle: String? {
        let status: DanmakuConnectionStatus?
        if hasOpenPanel {
            status = nil
        } else if roomInfoViewModel.showsFullUIDanmakuHint {
            status = roomInfoViewModel.fullUIDanmakuStatus
        } else {
            status = state == .danmu ? collapsedDanmakuStatus : nil
        }
        return status?.title ?? (hasOpenPanel ? nil : roomInfoViewModel.danmuStatusHint)
    }

    private var danmuHintBottomInset: CGFloat {
        guard showsFullUIBottomControls else { return TVFullUILayout.verticalSafeArea }
        let progressHeight = showsFullUIProgress ? TVPlayerTimeline.height + TVPlayerTimeline.buttonGap : 0
        return TVFullUIPlayerControlMetrics.bottomControlBand + progressHeight + 8
    }

    private var fullUIDanmakuHint: some View {
        let title = fullUIDanmakuHintTitle
        return ZStack(alignment: .bottom) {
            if let title {
                Text(title)
                    .font(Font(Self.fullUIDanmakuHintFont))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Self.fullUIDanmakuHintHorizontalInset)
                    .padding(.vertical, 14)
                    .tvPlayerGlass(in: Capsule(), interactive: false)
                    .padding(.bottom, danmuHintBottomInset)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .animation(visibilityAnimation, value: title)
        .environment(\.colorScheme, .dark)
    }

    private var fullUIRelatedRoomsDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: TVFullUIPlayerControlMetrics.spacing) {
                ForEach(relatedSections) { section in
                    relatedRoomTab(section)
                }
            }
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .focusSection()
            .onChange(of: topState) { _, focus in
                if case .section(let index) = focus { selectIndex = index }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: TVFullUILayout.gridCardSpacing) {
                    relatedRoomCards
                }
                // 渐隐遮罩内给系统卡片的聚焦放大留出上沿空间。
                .padding(.top, 24)
            }
            .id(selectIndex)
            .contentMargins(.horizontal, TVFullUILayout.horizontalSafeArea, for: .scrollContent)
            .fixedSize(horizontal: false, vertical: true)
            .scrollClipDisabled()
            .mask {
                HStack(spacing: 0) {
                    Color.white
                    LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 48)
                }
            }
            .focusSection()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, TVFullUILayout.verticalSafeArea)
        .padding(.bottom, 64)
        .background {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.62), location: 0.16),
                .init(color: .black.opacity(0.82), location: 0.55),
                .init(color: .black.opacity(0.94), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .defaultFocus($topState, .section(selectIndex))
    }

    private func relatedRoomTab(_ section: TVRelatedRoomSection) -> some View {
        let isFocused = topState == .section(section.id)
        let selected = selectIndex == section.id
        return Button {
            selectIndex = section.id
            topState = .list(0)
        } label: {
            Text(section.title)
                .font(TVFullUIType.panelSection)
                .lineLimit(1)
        }
        .buttonStyle(TVLivePlayerControlButtonStyle(isFocused: isFocused, shape: .capsule, isSelected: selected))
        .focusEffectDisabled()
        .animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion), value: selected && !isFocused)
        .focused($topState, equals: .section(section.id))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onMoveCommand { direction in
            if direction == .down { topState = .list(0) }
        }
    }

    @ViewBuilder
    private var relatedRoomCards: some View {
        if usesFullUI {
            if let section = relatedSections.first(where: { $0.id == selectIndex }) {
                ForEach(section.rooms.tvIndexedRooms, id: \.element.id) { index, room in
                    TVRelatedRoomCard(room: room, index: index, section: section.id,
                                      changeRoom: changeRoom, drawerFocus: $topState)
                }
            }
        } else {
            ForEach(sectionList.indices, id: \.self) { index in
                relatedRoomCard(sectionList[index], at: index)
            }
        }
    }

    private func relatedRoomCard(_ room: LiveModel, at index: Int) -> some View {
        PlayerControlCardView(changeRoom: changeRoom, drawerFocus: $topState)
            .environment(PlayerControlCardViewModel(liveModel: room, cardIndex: index, selectIndex: selectIndex))
    }

    private func handleBackCommand() {
        guard !fullUIAccountRecoveryIsActive else { return }
        if usesFullUI, relatedRoomsRequest != nil {
            relatedRoomsRequest = nil
            return
        }
        if showSubtitleLanguages {
            showSubtitleLanguages = false
            return
        }
        if roomInfoViewModel.showTop {
            logNavigation("closeRelatedRooms")
            if usesFullUI {
                closeRelatedRoomsDrawer()
                return
            }
            withAnimation {
                roomInfoViewModel.showTop = false
            }
            topState = nil
            DispatchQueue.main.async {
                if roomInfoViewModel.showControl {
                    restoreControlFocus()
                } else {
                    restoreHiddenControlFocus()
                }
            }
            return
        }

        if roomInfoViewModel.showDanmuSettingView {
            roomInfoViewModel.showDanmuSettingView = false
            showDanmuSetting = false
            state = roomInfoViewModel.lastOptionState
            roomInfoViewModel.showControl = true
            return
        }

        if showStatisticsPanel {
            hideStatisticsPanel()
            return
        }

        if showQualityPanel {
            hideQualityPanel()
            return
        }

        if settingsPage != nil {
            closeSettingsPage()
            return
        }

        if usesFullUI, timeline.target != nil {
            timeline.cancelScrubbing()
            return
        }

        if roomInfoViewModel.showControl {
            logNavigation("hideControls")
            if usesFullUI {
                hideFullUIControls()
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    roomInfoViewModel.showControl = false
                }
            }
        } else {
            logNavigation("endPlayback")
            roomInfoViewModel.stopLiveStatusPolling()
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.playerEndPlay, object: nil)
        }
    }

    private func logNavigation(_ event: String) {
        let message = "PlayerNavigation \(event) top=\(roomInfoViewModel.showTop) controls=\(roomInfoViewModel.showControl) focus=\(String(describing: state)) topFocus=\(String(describing: topState))"
        Logger.debug(message, category: .ui)
        #if DEBUG
        os_log("%{public}@", log: Self.navigationLog, type: .default, message)
        #endif
    }

    private func showStatisticsAction() {
        if usesFullUI {
            // 设置和统计占用同一抽屉，切换时避免两个外框同时滑动。
            withAnimation(nil) {
                settingsPage = nil
                showStatisticsPanel = true
            }
            return
        }
        guard ensureControlVisible() else { return }
        roomInfoViewModel.lastOptionState = state ?? .playPause
        state = nil
        withAnimation(.easeInOut(duration: 0.28)) {
            showStatisticsPanel = true
            roomInfoViewModel.showControl = false
        }
    }

    private func hideStatisticsPanel() {
        if usesFullUI {
            withAnimation(nil) {
                showStatisticsPanel = false
                settingsReturnFocus = .statistics
                settingsPage = .menu
            }
            return
        }
        withAnimation(.easeInOut(duration: 0.28)) {
            showStatisticsPanel = false
            roomInfoViewModel.showControl = true
        }
    }

    private func showQualityAction() {
        guard ensureControlVisible() else { return }
        roomInfoViewModel.lastOptionState = usesFullUI ? .playQuality : (state ?? .playQuality)
        state = nil
        withAnimation(usesFullUI ? visibilityAnimation : .easeInOut(duration: 0.28)) {
            showQualityPanel = true
            roomInfoViewModel.showControl = false
        }
    }

    private func hideQualityPanel() {
        qualityLoginReturnTarget = nil
        withAnimation(usesFullUI ? visibilityAnimation : .easeInOut(duration: 0.28)) {
            showQualityPanel = false
            roomInfoViewModel.showControl = true
        }
    }

    private func openSettingsPanel() {
        roomInfoViewModel.lastOptionState = .settings
        settingsReturnFocus = nil
        state = nil
        withAnimation(visibilityAnimation) { settingsPage = .menu }
    }

    private func closeSettingsPage() {
        switch settingsPage {
        case .danmaku:
            settingsReturnFocus = .danmaku
        case .subtitles:
            settingsReturnFocus = .subtitles
        case .playback:
            settingsReturnFocus = .playback
        case .sleepTimer:
            settingsReturnFocus = .sleepTimer
        case .menu, nil:
            dismissSettingsPanel()
            return
        }
        withAnimation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)) {
            settingsPage = .menu
        }
    }

    private func dismissSettingsPanel() {
        withAnimation(visibilityAnimation) { settingsPage = nil }
        restoreControlFocus()
    }

    private func toggleFullUIPlayback() {
        guard !hasOpenPanel, timeline.target == nil, !timeline.isCommitting else { return }
        revealFullUIControls()
        roomInfoViewModel.togglePlayPause()
        hideGeneration = UUID()
    }

    private func revealFullUIControls() {
        guard !roomInfoViewModel.showControl else { return }
        roomInfoViewModel.lastOptionState = .playPause
        withAnimation(visibilityAnimation) { roomInfoViewModel.showControl = true }
    }

    private func hideFullUIControls() {
        withAnimation(visibilityAnimation) { roomInfoViewModel.showControl = false }
    }

    private var shouldShowHiddenControlAnchors: Bool {
        !roomInfoViewModel.showControl && !hasOpenPanel
    }

    @ViewBuilder
    private var hiddenControlAnchorOverlay: some View {
        if usesFullUI {
            fullUIHiddenControlAnchorOverlay
        } else {
            legacyHiddenControlAnchorOverlay
        }
    }

    private var fullUIHiddenControlAnchorOverlay: some View {
        Button(action: revealFullUIControls) {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(TVFullUIHiddenControlButtonStyle())
        .focused($state, equals: .reveal)
        .defaultFocus($state, .reveal)
        .accessibilityLabel("显示播放控制")
        .onMoveCommand { direction in
            if direction == .down { showRelatedRoomsPanel() }
            else { revealFullUIControls() }
        }
    }

    private var legacyHiddenControlAnchorOverlay: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom, spacing: 15) {
                hiddenControlAnchor(width: 40, height: 40, focus: .left)
                    .padding(.leading, -80)

                VStack(spacing: 20) {
                    HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 0) {
                        hiddenControlAnchor(width: usesFullUI ? 70 : 50, height: usesFullUI ? 70 : 60, focus: .playPause)
                        hiddenControlAnchor(width: usesFullUI ? 70 : 50, height: usesFullUI ? 70 : 60, focus: .refresh)
                        hiddenControlAnchor(width: usesFullUI ? 70 : 50, height: usesFullUI ? 70 : 60, focus: .favorite)
                    }
                    .padding(.horizontal, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 5)
                    .padding(.vertical, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 10)

                    if !usesFullUI {
                    hiddenControlAnchor(width: 150, height: 40, focus: .list)
                    }
                }

                Spacer()

                VStack(spacing: 20) {
                    HStack(spacing: usesFullUI ? TVFullUIPlayerControlMetrics.spacing : 0) {
                        hiddenControlAnchor(width: 150, height: 60, focus: .playQuality)
                        if roomInfoViewModel.supportsDanmu {
                            Color.clear.frame(width: 15)
                            hiddenControlAnchor(width: 50, height: 60, focus: .danmuSetting)
                            hiddenControlAnchor(width: 50, height: 60, focus: .danmu)
                        }
                    }
                    .padding(.leading, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 15)
                    .padding(.trailing, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 0)
                    .padding(.vertical, usesFullUI ? TVFullUIPlayerControlMetrics.inset : 10)

                    if !usesFullUI {
                    hiddenControlAnchor(width: 150, height: 40, focus: .list)
                    }
                }

                hiddenControlAnchor(width: 40, height: 40, focus: .right)
                    .padding(.trailing, -80)
            }
            .frame(height: 150)
            .offset(y: 220)
        }
        .ignoresSafeArea()
    }

    private func hiddenControlAnchor(width: CGFloat, height: CGFloat, focus: PlayControlFocusableField) -> some View {
        Button(action: {
            pendingVisibleFocusAfterReveal = resolvedVisibleControlFocus(from: focus)
            roomInfoViewModel.showControl = true
        }) {
            Color.clear
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($state, equals: focus)
        .onMoveCommand { direction in
            handleHiddenAnchorMove(from: focus, direction: direction)
        }
    }

    private func restoreControlFocus() {
        guard !hasOpenPanel else { return }
        if usesFullUI {
            state = resolvedVisibleControlFocus(from: roomInfoViewModel.lastOptionState)
            return
        }

        let preferredFocus = pendingVisibleFocusAfterReveal ?? (state == .list ? roomInfoViewModel.lastOptionState : (state ?? roomInfoViewModel.lastOptionState))
        let target = resolvedVisibleControlFocus(from: preferredFocus)
        let generation = subtitleFocusGeneration
        DispatchQueue.main.async {
            guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
            state = nil
            DispatchQueue.main.async {
                guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
                state = target
                pendingVisibleFocusAfterReveal = nil
            }
        }
    }

    private func handleHiddenAnchorMove(from focus: PlayControlFocusableField, direction: MoveCommandDirection) {
        guard shouldShowHiddenControlAnchors else {
            return
        }


        switch direction {
        case .down:
            showRelatedRoomsPanel()
        case .left, .right:
            guard let target = nextVisibleFocus(from: focus, direction: direction) else {
                return
            }

            pendingVisibleFocusAfterReveal = target
            withAnimation(.easeInOut(duration: 0.2)) {
                roomInfoViewModel.showControl = true
            }
        default:
            break
        }
    }

    private func restoreHiddenControlFocus() {
        guard shouldShowHiddenControlAnchors else {
            return
        }
        if usesFullUI {
            state = .reveal
            return
        }

        let preferredFocus = state == .list ? roomInfoViewModel.lastOptionState : (state ?? roomInfoViewModel.lastOptionState)
        let target = resolvedHiddenAnchorFocus(from: preferredFocus)
        let generation = subtitleFocusGeneration

        suppressHiddenFocusActivation = true
        DispatchQueue.main.async {
            guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
            state = nil
            DispatchQueue.main.async {
                guard generation == subtitleFocusGeneration, !showSubtitleLanguages else { return }
                state = target
            }
        }
    }

    private func showRelatedRoomsPanel() {
        if usesFullUI {
            guard !hasOpenPanel, relatedRoomsRequest == nil else { return }
            hideGeneration = UUID()
            relatedRoomsRequest = UUID()
            return
        }
        logNavigation("openRelatedRooms")
        let initialSection = preferredTopSectionIndex()
        changeList(initialSection)

        withAnimation(.easeInOut(duration: 0.2)) {
            roomInfoViewModel.showTop = true
        }

        DispatchQueue.main.async {
            guard roomInfoViewModel.showTop else { return }
            topState = .section(initialSection)
        }
    }

    private func openRelatedRoomsDrawer(request: UUID) async {
        let current = roomInfoViewModel.currentRoom
        let sections = await availableRelatedSections()
        guard !Task.isCancelled, relatedRoomsRequest == request else { return }
        relatedRoomsRequest = nil
        guard current == roomInfoViewModel.currentRoom, !hasOpenPanel, scenePhase == .active else { return }
        guard let initial = sections.first(where: { $0.id == preferredTopSectionIndex() }) ?? sections.first else {
            roomInfoViewModel.showToast(false, title: "暂无关联房间")
            return
        }
        logNavigation("openRelatedRooms")
        if roomInfoViewModel.showControl {
            roomInfoViewModel.lastOptionState = resolvedVisibleControlFocus(from: state)
        }
        relatedSections = sections
        selectIndex = initial.id
        withAnimation(TVFullUIMotion.drawerPresent(reduceMotion: reduceMotion)) {
            roomInfoViewModel.showTop = true
        }
    }

    private func closeRelatedRoomsDrawer() {
        topState = nil
        withAnimation(TVFullUIMotion.drawerDismiss(reduceMotion: reduceMotion)) {
            roomInfoViewModel.showTop = false
        }
    }

    private func availableRelatedSections() async -> [TVRelatedRoomSection] {
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture { return [] }
        #endif
        let current = roomInfoViewModel.currentRoom
        let history = appViewModel.historyViewModel.watchList
        let store = ShortDramaProgressStore.shared
        let classification = await store.historyClassificationAsync(for: history)
        guard !Task.isCancelled else { return [] }
        if !history.isEmpty { await store.loadHistoryAsync(classification: classification) }
        guard !Task.isCancelled else { return [] }
        let liveHistory = store.liveHistory(from: history, classification: classification)
        let favorites = await Self.favoriteCandidates(current: current, rooms: appViewModel.favoriteViewModel.roomList)
        let recent = RoomSwitchCandidates.rooms(
            for: .history, currentRoom: current, favorites: [], history: liveHistory, category: []
        )
        let category = RoomSwitchCandidates.rooms(
            for: .category, currentRoom: current, favorites: [], history: [],
            category: roomInfoViewModel.roomType == .live ? roomInfoViewModel.roomList : []
        )
        return [
            TVRelatedRoomSection(id: 0, title: "收藏", rooms: favorites),
            TVRelatedRoomSection(id: 1, title: "历史", rooms: recent),
            TVRelatedRoomSection(id: 2, title: "分区", rooms: category)
        ].filter { !$0.rooms.isEmpty }
    }

    // Favorites may need manifest resolution for on-demand rooms.
    @concurrent
    private nonisolated static func favoriteCandidates(current: LiveModel, rooms: [LiveModel]) async -> [LiveModel] {
        RoomSwitchCandidates.rooms(for: .favorite, currentRoom: current, favorites: rooms,
                                   history: [], category: [], includesOnDemand: true)
    }

    /// 顶部面板是否显示「收藏」Tab。本地优先(Core 模型):有本地收藏就显示,不依赖 iCloud 是否就绪。
    private var showsFavoriteTopTab: Bool {
        !appViewModel.favoriteViewModel.roomList.isEmpty
    }

    private func preferredTopSectionIndex() -> Int {
        if roomInfoViewModel.roomType == .live {
            return 2
        }
        // 收藏 Tab 渲染了才默认聚焦它,否则退到「历史」(section 1),避免聚焦未渲染的 Tab。
        return showsFavoriteTopTab ? 0 : 1
    }

    private func resolvedVisibleControlFocus(from candidate: PlayControlFocusableField?) -> PlayControlFocusableField {
        if usesFullUI {
            switch candidate {
            case .refresh: return .refresh
            case .favorite: return .favorite
            case .danmu, .danmuSetting: return firstRightControl
            case .playQuality: return .playQuality
            case .settings: return .settings
            default: return .playPause
            }
        }
        switch candidate {
        case .danmu, .danmuSetting:
            return roomInfoViewModel.supportsDanmu ? (candidate ?? .playQuality) : .playQuality
        case .refresh, .favorite, .playQuality, .left, .right:
            return candidate ?? .playPause
        case .playPause:
            return .playPause
        default:
            return .playPause
        }
    }

    private func handleFullUIControlMove(_ direction: MoveCommandDirection) {
        hideGeneration = UUID()
        switch direction {
        case .up where roomInfoViewModel.isOnDemand && timeline.canSeek && !timeline.isCommitting:
            focusBeforeProgress = resolvedVisibleControlFocus(from: state)
            state = .progress
        case .down:
            showRelatedRoomsPanel()
        case .left, .right:
            var controls: [PlayControlFocusableField] = [.playPause, .refresh, .favorite]
            if roomInfoViewModel.supportsDanmu { controls.append(.danmu) }
            controls += [.playQuality, .settings]
            guard let state, let index = controls.firstIndex(of: state) else { return }
            let offset = direction == .left ? -1 : 1
            self.state = controls[(index + offset + controls.count) % controls.count]
        default:
            break
        }
    }

    private var firstRightControl: PlayControlFocusableField {
        roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
    }

    private func resolvedHiddenAnchorFocus(from candidate: PlayControlFocusableField?) -> PlayControlFocusableField {
        switch candidate {
        case .danmu, .danmuSetting:
            return roomInfoViewModel.supportsDanmu ? (candidate ?? .playQuality) : .playQuality
        case .playPause, .refresh, .favorite, .playQuality, .list, .left, .right:
            return candidate ?? .playPause
        default:
            return .playPause
        }
    }

    private func nextVisibleFocus(from focus: PlayControlFocusableField, direction: MoveCommandDirection) -> PlayControlFocusableField? {
        switch (focus, direction) {
        case (.left, .right):
            return .playPause
        case (.playPause, .left):
            return .left
        case (.playPause, .right):
            return .refresh
        case (.refresh, .left):
            return .playPause
        case (.refresh, .right):
            return .favorite
        case (.favorite, .left):
            return .refresh
        case (.favorite, .right):
            return .playQuality
        case (.playQuality, .left):
            return .favorite
        case (.playQuality, .right):
            return roomInfoViewModel.supportsDanmu ? .danmuSetting : .right
        case (.danmuSetting, .left):
            return .playQuality
        case (.danmuSetting, .right):
            return .danmu
        case (.danmu, .left):
            return .danmuSetting
        case (.danmu, .right):
            return .right
        case (.right, .left):
            return roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
        default:
            return nil
        }
    }
    
    private func toggleFullUIFavorite() {
        guard !roomInfoViewModel.currentRoomLikeLoading else { return }
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture {
            roomInfoViewModel.currentRoomIsLiked.toggle()
            roomInfoViewModel.showToast(true, title: roomInfoViewModel.currentRoomIsLiked ? "收藏成功" : "取消收藏成功")
            return
        }
        #endif
        let requestedRoom = roomInfoViewModel.currentRoom
        roomInfoViewModel.currentRoomLikeLoading = true
        let isAdding = !appViewModel.favoriteViewModel.isFavorited(room: requestedRoom)
        Task { @MainActor in
            // 换台后仍完成原房间的收藏操作，但不给新房间写入状态或提示。
            @MainActor func isCurrentRoom() -> Bool { roomInfoViewModel.currentRoom == requestedRoom }
            defer {
                if isCurrentRoom() { roomInfoViewModel.currentRoomLikeLoading = false }
            }
            do {
                var room = requestedRoom
                if isAdding {
                    room.liveState = try await ApiManager.getCurrentRoomLiveState(
                        roomId: room.roomId, userId: room.userId, liveType: room.liveType
                    ).rawValue
                    if isCurrentRoom() { roomInfoViewModel.currentRoom.liveState = room.liveState }
                    try await appViewModel.favoriteViewModel.addFavorite(room: room)
                } else {
                    try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: room)
                }
                if appViewModel.pluginAvailability.hasAvailablePlugins {
                    TopShelfManager.publish(favorites: appViewModel.favoriteViewModel.roomList)
                }
                guard isCurrentRoom() else { return }
                roomInfoViewModel.currentRoomIsLiked = isAdding
                roomInfoViewModel.showToast(true, title: isAdding ? "收藏成功" : "取消收藏成功")
            } catch {
                guard isCurrentRoom() else { return }
                let detail = FavoriteService.formatErrorCode(error: error)
                roomInfoViewModel.showToast(false, title: isAdding ? "收藏失败：\(detail)" : "取消收藏失败：\(detail)")
            }
        }
    }

    func favoriteAction() {
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture { roomInfoViewModel.currentRoomIsLiked.toggle(); return }
        #endif
        roomInfoViewModel.currentRoomLikeLoading = true
        let isAdding = appViewModel.favoriteViewModel.roomList.contains(where: { roomInfoViewModel.currentRoom == $0 }) == false
        Task { @MainActor in
            defer { roomInfoViewModel.currentRoomLikeLoading = false }
            do {
                if isAdding {
                    roomInfoViewModel.currentRoom.liveState = try await ApiManager.getCurrentRoomLiveState(
                        roomId: roomInfoViewModel.currentRoom.roomId,
                        userId: roomInfoViewModel.currentRoom.userId,
                        liveType: roomInfoViewModel.currentRoom.liveType
                    ).rawValue
                    try await appViewModel.favoriteViewModel.addFavorite(room: roomInfoViewModel.currentRoom)
                    roomInfoViewModel.currentRoomIsLiked = true
                    roomInfoViewModel.showToast(true, title: "收藏成功")
                } else {
                    try await appViewModel.favoriteViewModel.removeFavoriteRoom(room: roomInfoViewModel.currentRoom)
                    roomInfoViewModel.currentRoomIsLiked = false
                    roomInfoViewModel.showToast(true, title: "取消收藏成功")
                }
                TopShelfManager.notifyContentChanged()
            } catch {
                let detail = FavoriteService.formatErrorCode(error: error)
                roomInfoViewModel.showToast(false, title: isAdding ? "收藏失败：\(detail)" : "取消收藏失败：\(detail)")
            }
        }
    }

    func refreshAction() {
        guard ensureControlVisible() else { return }
        roomInfoViewModel.refreshPlayback()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: {
            if playerCoordinator.playerLayer?.player.isPlaying ?? false == false {
                playerCoordinator.playerLayer?.play()
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: {
                    roomInfoViewModel.showControlView = false
                })
            }
        })
    }
    
    func favoriteBtnAction() {
        guard ensureControlVisible() else { return }
        favoriteAction()
    }
    
    private var showsDanmaku: Bool {
        #if DEBUG
        if let audit = roomInfoViewModel.tvUIAuditSettings { return audit.showDanmu }
        #endif
        return appViewModel.danmuSettingsViewModel.showDanmu
    }

    func danmuAction() {
        guard ensureControlVisible() else { return }
        guard roomInfoViewModel.supportsDanmu else { return }
        #if DEBUG
        if let audit = roomInfoViewModel.tvUIAuditSettings { audit.showDanmu.toggle(); return }
        #endif
        appViewModel.danmuSettingsViewModel.showDanmu.toggle()
    }

    @discardableResult
    private func ensureControlVisible() -> Bool {
        if usesFullUI { hideGeneration = UUID() }
        if roomInfoViewModel.showControl == false {
            roomInfoViewModel.showControl = true
            return false
        }
        return true
    }

    private func presentVolumeHUD() {
        volumeHUDHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            showVolumeHUD = true
        }
        volumeHUDHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showVolumeHUD = false
            }
        }
    }


    private func volumeIconName(for value: Float) -> String {
        if value <= 0.001 {
            return "speaker.slash.fill"
        } else if value < 0.34 {
            return "speaker.wave.1.fill"
        } else if value < 0.67 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    private func volumeIcon(for value: Float) -> some View {
        Image(systemName: volumeIconName(for: value))
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36)
            .contentTransition(.symbolEffect(.replace))
    }

    private var volumeHUDView: some View {
        let raw = systemVolumeObserver.volume
        let value = CGFloat(max(0.0, min(1.0, raw)))
        return HStack(spacing: 14) {
            volumeIcon(for: raw)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.25))
                    Capsule()
                        .fill(.white)
                        .frame(width: max(2, geo.size.width * value))
                }
            }
            .frame(width: 280, height: 8)

            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: usesFullUI ? 23 : 20, weight: usesFullUI ? .medium : .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .adaptiveGlassEffectCapsule()
    }

    /// 弹幕状态气泡:黑色半透明胶囊 + 白字
    private func danmuHintBubble(text: String) -> some View {
        Text(text)
            .font(.system(size: 24, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.black.opacity(0.6), in: Capsule())
    }

    @ViewBuilder
    private func qualityLabel() -> some View {
        if usesFullUI {
            Text(roomInfoViewModel.currentPlayQualityString)
                .font(.system(size: 30, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(.white)
        } else if #available(tvOS 26.0, *) {
            Text(roomInfoViewModel.currentPlayQualityString)
                .font(.system(size: 30, weight: .bold))
                .frame(height: 50, alignment: .center)
                .foregroundStyle(.white)
        }else {
            Text(roomInfoViewModel.currentPlayQualityString)
                .font(.system(size: 30, weight: .bold))
                .frame(height: 50, alignment: .center)
                .padding(.top, 10)
                .foregroundStyle(.white)
        }
    }
    
    func isListContentField(_ field: PlayControlFocusableField?) -> Bool {
        if case .listContent(_) = field {
            return true
        }
        return false
    }
    
    @MainActor func changeRoom(_ liveModel: LiveModel) {
        #if DEBUG
        if roomInfoViewModel.isTVUIAuditFixture { closeRelatedRoomsDrawer(); return }
        #endif
        #if canImport(KSPlayer)
        if usesFullUI, TVVodRoute.matches(room: liveModel, appViewModel: appViewModel)
            || TVShortDramaRoute.matches(room: liveModel, appViewModel: appViewModel) {
            closeRelatedRoomsDrawer()
            onRouteOnDemandRoom(liveModel)
            return
        }
        #endif
        if liveModel.liveState == "" || liveModel.liveState == LiveState.unknow.rawValue
            || (usesFullUI && liveModel.liveState.flatMap(LiveState.init(rawValue:)) == nil) {
            roomInfoViewModel.showToast(false, title: "请等待房间状态同步")
        }else if liveModel.liveState == LiveState.close.rawValue {
            roomInfoViewModel.showToast(false, title: "主播已经下播")
        }else {
            if usesFullUI { closeRelatedRoomsDrawer() }
            roomInfoViewModel.reloadRoom(liveModel: liveModel)
            if usesFullUI {
                // 与 iOS / macOS 一致：换台后把新房间记为最近观看。
                appViewModel.historyViewModel.addHistory(room: liveModel)
            }
        }
    }
    
    private func changeList(_ index: Int) {
        selectIndex = index
        switch index {
        case 0:
            sectionList = appViewModel.favoriteViewModel.roomList.filter { $0.liveState == LiveState.live.rawValue }
        case 1:
            sectionList = appViewModel.historyViewModel.watchList
        case 2:
            sectionList = roomInfoViewModel.roomList
        default:
            sectionList = []
        }
    }
    
}

private struct TVRoomTimelineButton: View {
    let timeline: KSRoomSeekTimeline
    let focus: FocusState<PlayControlFocusableField?>.Binding
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TVPlayerTimeline(elapsed: timeline.elapsed, duration: timeline.duration, target: timeline.target,
                             isFocused: focus.wrappedValue == .progress)
        }
        .buttonStyle(TVFullUIHiddenControlButtonStyle())
        .focused(focus, equals: .progress)
        .focusSection()
        .disabled(!timeline.canSeek)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(tvPlayerTimeLabel(timeline.target ?? timeline.elapsed))，总时长\(tvPlayerTimeLabel(timeline.duration))")
    }
}

private struct TVPlayerBackCommand: ViewModifier {
    let fullUI: Bool
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if fullUI {
            content.tvFullUIBackCommand(enabled: enabled, perform: action)
        } else {
            content.onExitCommand(perform: action)
                .onKeyPress(.escape, phases: .all) { press in
                    if press.phase == .up { action() }
                    return .handled
                }
        }
    }
}

private struct TVFullUIPlayPauseModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onPlayPauseCommand(perform: enabled ? action : nil)
    }
}
