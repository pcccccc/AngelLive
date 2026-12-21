import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

extension PlayerControlView {
    private var panelTransition: AnyTransition {
        .tvRightDrawerTransition(reduceMotion: reduceMotion)
    }

    private func topTabLabel(_ title: String) -> some View {
        Text(title)
            .font(.title3.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, usesFullUI ? 0 : 22)
            .padding(.vertical, usesFullUI ? 0 : 8)
            .contentShape(Capsule())
    }

    var controlLayers: some View {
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
                            legacyDanmuSettings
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
}
