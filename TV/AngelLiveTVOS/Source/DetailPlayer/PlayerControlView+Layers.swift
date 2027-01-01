import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

extension PlayerControlView {
    private var panelTransition: AnyTransition {
        .tvRightDrawerTransition(reduceMotion: reduceMotion)
    }

    var controlLayers: some View {
        ZStack {
            if showsBottomControls {
                TVPlayerScrim(topOpacity: roomInfoViewModel.isOnDemand ? 0.65 : 0.68)
                    .transition(.opacity.animation(visibilityAnimation))
            }
            if settingsPage != nil || showStatisticsPanel || showQualityPanel {
                TVSurface.drawerScrim
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    .zIndex(4)
            }

            if roomInfoViewModel.showTop {
                relatedRoomsDrawer
                    .transition(.tvBottomDrawerTransition(reduceMotion: reduceMotion))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            } else {
                let showsTips = roomInfoViewModel.showTips && !hasOpenPanel && !showsBottomControls
                VStack {
                    HStack {
                        Spacer()
                        VStack {
                            Spacer()
                                .frame(height: TVLayout.verticalSafeArea)
                            Text("按下键查看关联房间")
                                .foregroundStyle(.white)
                            Image(systemName: "chevron.compact.down")
                                .foregroundStyle(.white)
                        }
                        .shimmering(active: showsTips && scenePhase == .active && !reduceMotion)
                        Spacer()
                    }
                    Spacer()
                }
                .opacity(showsTips ? 1 : 0)
                if showGuidePanel, let channel = roomInfoViewModel.currentRoom.playlistChannel {
                    TVPlayerGuideOverlay(channel: channel, close: closeGuide)
                        .environment(appViewModel)
                        .zIndex(5)
                }
                if let settingsPage {
                    GeometryReader { geometry in
                        TVLivePlayerSettingsPanel(
                            page: settingsPage, returnsFrom: settingsReturnFocus,
                            sleepTimer: sleepTimer, onSetSleepTimer: onSetSleepTimer,
                            onOpen: { page in
                                withAnimation(TVMotion.panelSubpage(reduceMotion: reduceMotion)) {
                                    self.settingsPage = page
                                }
                            },
                            languageSheetDismissal: languageSheetDismissal,
                            onStatistics: showStatisticsAction,
                            onFavorite: toggleFavorite,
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
                                qualityTitle: roomInfoViewModel.qualityTitle,
                                streamURL: roomInfoViewModel.currentPlayURL
                            ) {
                                hideStatisticsPanel()
                            }
                            .tvPlayerPanelFrame(in: geometry.size)
                            .transition(panelTransition)
                        }
                    }
                    .zIndex(5)
                }

                if showQualityPanel {
                    GeometryReader { geometry in
                        HStack {
                            Spacer()
                            TVQualitySelectionPanel(
                                accountRecoveryIsActive: accountRecoveryIsActive,
                                loginReturnQuality: $qualityLoginReturnTarget,
                                onSelect: { cdnIndex, urlIndex in
                                    let result = roomInfoViewModel.selectPlaybackQuality(cdnIndex: cdnIndex, urlIndex: urlIndex)
                                    guard result == .accepted else { return result }
                                    hideQualityPanel()
                                    return result
                                },
                                onClose: {
                                    hideQualityPanel()
                                }
                            )
                            .tvPlayerPanelFrame(in: geometry.size)
                            .transition(panelTransition)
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

                danmakuHint
                    .zIndex(7)

                if showsBottomControls {
                    bottomControls
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if !roomInfoViewModel.isOnDemand && !hasOpenPanel {
                if showsBottomControls {
                    TVLivePlayerControlHeader(
                        room: roomInfoViewModel.currentRoom,
                        translatesTitle: !roomInfoViewModel.isTVUIAuditFixture
                    )
                    .transition(.opacity.animation(visibilityAnimation))
                } else if showsRoomBanner && !roomInfoViewModel.showToast {
                    roomBanner
                }
            }
        }
    }
}
