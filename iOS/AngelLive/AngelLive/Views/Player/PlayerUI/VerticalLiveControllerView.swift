#if canImport(KSPlayer)

//
//  VerticalLiveControllerView.swift
//  AngelLive
//
//  Created by pangchong on 10/31/25.
//

import SwiftUI
import KSPlayer
import KSPlayerUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import UIKit

/// 竖屏直播专用控制层
/// 设计参考沉浸式竖屏直播布局
struct VerticalLiveControllerView: View {
    @ObservedObject private var model: KSVideoPlayerModel
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(\.playlistGuidePresented) private var guidePresented
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isIPadFullscreen) private var isIPadFullscreen: Binding<Bool>
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presentToast) private var presentToast
    @Environment(\.verticalLiveControlsVisible) private var controlsVisible
    @Environment(\.verticalLiveControlPopupPresented) private var controlPopupPresented
    @Environment(\.portraitControlsMotion) private var controlsMotion
    @Environment(\.portraitRoomPageActions) private var portraitRoomPageActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFavoriteAnimating = false
    @State private var showStreamerInfo = false
    @State private var showQualityPanel = false
    @State private var moreActionSheetPresented = false
    @State private var railWidth = PlayerChrome.controlSize
    private let onOpenRoomSwitcher: (() -> Void)?
    private let onTogglePictureInPicture: (() -> Void)?

    /// 判断是否已收藏
    private var isFavorited: Bool {
        favoriteModel.isFavorited(room: viewModel.currentRoom)
    }

    init(
        model: KSVideoPlayerModel,
        onOpenRoomSwitcher: (() -> Void)? = nil,
        onTogglePictureInPicture: (() -> Void)? = nil
    ) {
        self.model = model
        self.onOpenRoomSwitcher = onOpenRoomSwitcher
        self.onTogglePictureInPicture = onTogglePictureInPicture
    }

    var body: some View {
        GeometryReader { geometry in
            let visible = controlsVisible.wrappedValue
            ZStack {
                ZStack {
                    topBar(availableWidth: geometry.size.width)

                    if viewModel.supportsDanmu {
                        VerticalLiveChatOverlay(maximumWidth: max(0, geometry.size.width
                            - 2 * PlayerChrome.inset - railWidth - 8))
                            .allowsHitTesting(false)
                    }

                    bottomRightArea
                }
                .modifier(PortraitControlsOffset(
                    motion: viewModel.isOnDemand ? nil : controlsMotion,
                    width: geometry.size.width,
                    visible: visible,
                    reduceMotion: reduceMotion
                ))
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)

                if viewModel.supportsDanmu {
                    PlayerDanmakuStatus(status: viewModel.danmakuConnectionStatus, controlsVisible: visible)
                        .animation(PlayerChrome.visibilityAnimation(visible, reduceMotion: reduceMotion), value: visible)
                }

            }
            .clipped()
        }
        .roomPlayerSheet(isPresented: $showStreamerInfo) {
            StreamerInfoSheet(room: viewModel.currentRoom)
        }
        .modifier(QualitySelectionPresentation(isShowing: $showQualityPanel))
        .environment(\.colorScheme, .dark)
        .onChange(of: showQualityPanel || showStreamerInfo || moreActionSheetPresented, initial: true) { _, presented in
            controlPopupPresented.wrappedValue = presented
        }
        .onDisappear {
            controlPopupPresented.wrappedValue = false
        }
    }

    // MARK: - 顶部信息栏

    private func topBar(availableWidth: CGFloat) -> some View {
        let inset = PlayerChrome.inset
        let backWidth = inset + PlayerBackButton.visibleGlyphWidth + 12
        // Leave clear space at the trailing edge in addition to the standard inset.
        let trailingClearance: CGFloat = 60
        let maximumStreamerWidth = max(0, availableWidth - backWidth - inset - trailingClearance)
        return VStack {
            HStack(spacing: 0) {
                PlayerBackButton(width: backWidth, symbolLeadingInset: inset) {
                    dismiss()
                }

                PlayerGlassGroup {
                    streamerControls(maximumWidth: maximumStreamerWidth)
                }

                Spacer(minLength: 0)
            }
            .padding(.trailing, inset)
            .padding(.top, inset)
            Spacer()
        }
    }

    private static let avatarSize: CGFloat = 28

    private func streamerControls(maximumWidth: CGFloat) -> some View {
        let name = viewModel.currentRoom.userName.orDash
        let nameFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
        let nameWidth = (BracketSafeName(name).fullTitle as NSString)
            .size(withAttributes: [.font: nameFont]).width.rounded(.up)
        let spacing: CGFloat = 8
        let maximumTextWidth = max(0, maximumWidth - Self.avatarSize - 2 * spacing - PlayerChrome.controlSize)
        let preferredNameWidth = max(nameWidth, 6 * nameFont.pointSize)
        let popularity = PlaybackDisplay.popularityTitle(viewModel.currentRoom.liveWatchedCount)

        return HStack(spacing: 0) {
            Button {
                showStreamerInfo = true
            } label: {
                HStack(spacing: spacing) {
                    avatar
                    PlayerName(name, font: nameFont, maximumWidth: min(nameWidth, maximumTextWidth))

                    if let popularity,
                       preferredNameWidth + spacing + PlayerHeatLabelStyle.width(for: popularity) <= maximumTextWidth {
                        Label {
                            Text(popularity)
                        } icon: {
                            KubaiLineIcon(.flame, progress: 0, size: PlayerHeatLabelStyle.iconSize,
                                          strokeWidth: 2.0, variant: .fill, color: .white.opacity(0.86))
                                .accessibilityHidden(true)
                        }
                            .labelStyle(PlayerHeatLabelStyle())
                            .fixedSize()
                    }
                }
                .padding(.leading, spacing)
                .frame(minHeight: PlayerChrome.controlSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Task { await toggleFavorite() }
            } label: {
                KubaiLineIcon(.heart, trigger: isFavoriteAnimating, size: 21, strokeWidth: 2.2,
                              variant: isFavorited ? .fill : .outline, color: isFavorited ? .red : .white)
                    .accessibilityHidden(true)
                    .frame(width: PlayerChrome.controlSize, height: PlayerChrome.controlSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorited ? "取消收藏" : "收藏")
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Helper Methods

    private var avatar: some View {
        Group {
            if !viewModel.currentRoom.userHeadImg.isEmpty,
               let avatarURL = URL(string: viewModel.currentRoom.userHeadImg) {
                KFAnimatedImage.pluginURL(avatarURL, liveType: viewModel.currentRoom.liveType)
                    .playerAvatar(diameter: Self.avatarSize, displayScale: displayScale)
                    .placeholder { verticalAvatarFallback }
                    .aspectRatio(contentMode: .fill)
            } else {
                verticalAvatarFallback
            }
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    /// 头像兜底（URL 空 / 加载失败）
    private var verticalAvatarFallback: some View {
        Circle()
            .fill(Color.gray.opacity(0.3))
            .overlay(
                PlayerChrome.avatarPlaceholder(for: viewModel.currentRoom, size: 18, color: .white.opacity(0.8))
            )
    }

    @MainActor
    private func toggleFavorite() async {
        let wasFavorited = isFavorited
        do {
            if wasFavorited {
                try await favoriteModel.removeFavoriteRoom(room: viewModel.currentRoom)
            } else {
                try await favoriteModel.addFavorite(room: viewModel.currentRoom)
            }
            // 成功后触发动画 + Toast(跟列表入口对齐)
            isFavoriteAnimating.toggle()
            presentToast(ToastValue(
                icon: Image(systemName: wasFavorited ? "heart.slash.fill" : "heart.fill"),
                message: wasFavorited ? "已取消收藏" : "收藏成功"
            ))
        } catch {
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            presentToast(ToastValue(
                icon: Image(systemName: "xmark.circle.fill"),
                message: wasFavorited ? "取消收藏失败:\(errorMessage)" : "收藏失败:\(errorMessage)"
            ))
            Logger.warning("收藏操作失败: \(error)", category: .favorite)
        }
    }

    // MARK: - 右下角区域

    private var bottomRightArea: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if viewModel.showsQualitySelection { qualityButton }

            if viewModel.currentRoom.playlistChannel != nil {
                Button { guidePresented.wrappedValue = true } label: {
                    KubaiLineIcon(.calendarClock, progress: 0, size: 21, strokeWidth: 2.1, color: .white)
                        .playerCircularControl()
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("节目单")
            }

            if let onOpenRoomSwitcher {
                Button(action: onOpenRoomSwitcher) {
                    KubaiLineIcon(.layers, progress: 0, size: 21, strokeWidth: 2.1, color: .white)
                        .accessibilityHidden(true)
                        .playerCircularControl()
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("换台")
            } else {
                Color.clear
                    .frame(width: PlayerChrome.controlSize, height: PlayerChrome.controlSize)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            moreActionsButton
        }
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            railWidth = width
        }
        .excludingPlayerPan(.control, when: controlsVisible.wrappedValue)
        .padding(.trailing, PlayerChrome.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }

    private var qualityButton: some View {
        let quality = viewModel.currentPlayQualityString.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullTitle = quality.isEmpty ? String(localized: "清晰度") : quality
        let title = PlaybackDisplay.compactQualityTitle(fullTitle)
        let size = PlayerChrome.controlSize
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let titleWidth = (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let label = Text(verbatim: title)
            .font(Font(font))
            .foregroundStyle(.white)
            .lineLimit(1)

        return Button {
            showQualityPanel = true
        } label: {
            if titleWidth <= size {
                label
                    .playerCircularControl()
                    .contentShape(Circle())
            } else {
                let width = min(76, titleWidth + 12)
                label
                    .padding(.horizontal, min(6, max(4, (width - titleWidth) / 2)))
                    .frame(width: width, height: size)
                    .playerGlass(in: Capsule())
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清晰度")
        .accessibilityValue(fullTitle)
    }

    private var moreActionsButton: MoreActionsButton {
        MoreActionsButton(
            room: viewModel.currentRoom,
            onClearChat: {
                if !viewModel.isOnDemand, let portraitRoomPageActions {
                    portraitRoomPageActions.setControlsVisible(false)
                } else {
                    controlsVisible.wrappedValue = false
                }
            },
            showQualityOption: false,
            onRefreshPlayback: refreshPlayback,
            supportsPictureInPicture: supportsPictureInPicture,
            onTogglePictureInPicture: onTogglePictureInPicture ?? togglePictureInPicture,
            showsDanmakuConnectionIssue: true,
            showsDanmakuSettings: true,
            popupPresented: $moreActionSheetPresented
        )
    }

    private var supportsPictureInPicture: Bool {
        model.config.playerLayer is KSComplexPlayerLayer
    }

    private func refreshPlayback() {
        guard activatePlaybackSurface() else { return }
        viewModel.refreshPlayback()
    }

    private func togglePictureInPicture() {
        guard activatePlaybackSurface(),
              let playerLayer = model.config.playerLayer as? KSComplexPlayerLayer else { return }
        if playerLayer.isPictureInPictureActive {
            playerLayer.pipStop(restoreUserInterface: true)
        } else {
            playerLayer.pipStart()
        }
    }

    private func activatePlaybackSurface() -> Bool {
        guard let surfaceID = viewModel.playbackSurfaceID else { return false }
        return PlaybackSessionRegistry.shared.activate(surfaceID)
    }
}

private struct VerticalLiveChatOverlay: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    let maximumWidth: CGFloat

    var body: some View {
        let usesAvoidance = viewModel.danmuSettings.avoidanceMode != .off
        let bubbleWidth = usesAvoidance ? maximumWidth * 0.85 : maximumWidth

        VStack {
            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                if scenePhase == .active {
                    ForEach(viewModel.danmuMessages.rows.suffix(usesAvoidance ? 3 : 6)) { message in
                        ChatBubbleView(message: message, wrapsAllText: usesAvoidance)
                    }
                }
            }
            .frame(maxWidth: bubbleWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, PlayerChrome.inset)
        }
    }
}

private struct PlayerHeatLabelStyle: LabelStyle {
    static let iconSize: CGFloat = 12
    private static let font = UIFont.systemFont(ofSize: 12)
    private static let spacing: CGFloat = 3

    static func width(for title: String) -> CGFloat {
        iconSize + spacing + (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Self.spacing) {
            configuration.icon
            configuration.title
        }
        .font(Font(Self.font))
    }
}

#endif
