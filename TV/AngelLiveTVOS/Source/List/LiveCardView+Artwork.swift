import SharedAssets
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

extension LiveCardView {
    private func cardImage(_ url: URL?, size: CGSize, liveType: LiveType) -> KFImage {
        KFImage.tvListThumbnail(url: url, size: size, displayScale: displayScale, liveType: liveType)
    }

    @ViewBuilder
    func coverArtwork(for room: LiveModel) -> some View {
        let native = PlaylistPlatformIdentity.isPlaylist(room.liveType) || DirectStreamPlatformIdentity.isDirectStream(room.liveType)
        let count = native ? "" : (room.liveWatchedCount?.formatWatchedCount() ?? "")
        ZStack(alignment: .topLeading) {
            if native {
                playlistLogoCover(room)
            } else {
                roomCover(for: room)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(native ? room.roomTitle.orDash : room.userName.orDash)
        .accessibilityValue(count.isEmpty ? "" : "观看人数 \(count)")
    }

    private func roomCover(for room: LiveModel) -> some View {
        let size = coverSize
        let url = URL(string: room.roomCover)
        return ZStack(alignment: .bottom) {
            coverBackground(url, liveType: room.liveType)
            cardImage(url, size: CGSize(width: size.width * 1.25, height: size.height * 1.25), liveType: room.liveType)
                .onFailure { _ in
                    Logger.warning("Room cover image loading failed", category: .ui)
                }
                .placeholder { placeholderImage }
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)

            Rectangle()
                .fill(cardGradient)
                .frame(height: 50)

            if let watchedCount = room.liveWatchedCount, !watchedCount.isEmpty {
                HStack {
                    Spacer()
                    watchedCountBadge(count: watchedCount)
                }
                .padding(.trailing, 10)
                .padding(.bottom, 10)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func coverBackground(_ url: URL?, liveType: LiveType) -> some View {
        KFImage.tvListThumbnail(
            url: url,
            size: CGSize(width: 96, height: 54),
            displayScale: 1,
            blurRadius: 10,
            liveType: liveType
        )
            .placeholder { placeholderImage }
            .resizable()
            .scaledToFill()
            .frame(width: coverSize.width, height: coverSize.height)
            .clipped()
            .overlay {
                RadialGradient(
                    colors: [.clear, .black.opacity(0.28)], center: .center,
                    startRadius: 0, endRadius: cardWidth / 2
                )
            }
    }

    // MARK: - 主播信息区域
    @ViewBuilder
    func streamerInfoSection(currentLiveModel: LiveModel) -> some View {
        let isDirect = DirectStreamPlatformIdentity.isDirectStream(currentLiveModel.liveType)
        let isPlaylist = PlaylistPlatformIdentity.isPlaylist(currentLiveModel.liveType)
        let avatarSize = TVLayout.roomAvatarSize
        HStack(spacing: TVLayout.roomAvatarSpacing) {
            // 主播头像
            Group {
                if isDirect {
                    Circle().fill(.quaternary)
                        .overlay {
                            Image(systemName: TVPlatformIconProvider.directStreamSymbol)
                                .font(TVTypography.cardMeta)
                                .accessibilityHidden(true)
                        }
                } else if isPlaylist {
                    ZStack {
                        Circle().fill(.quaternary)
                        if let avatarURL = URL(string: currentLiveModel.userHeadImg), !currentLiveModel.userHeadImg.isEmpty {
                            cardImage(avatarURL, size: CGSize(width: 30, height: 30), liveType: currentLiveModel.liveType)
                                .placeholder { playlistMonogram(currentLiveModel, size: 23) }
                                .resizable()
                                .scaledToFit()
                                .padding(7)
                        } else {
                            playlistMonogram(currentLiveModel, size: 23)
                        }
                    }
                } else if !currentLiveModel.userHeadImg.isEmpty,
                   let avatarURL = URL(string: currentLiveModel.userHeadImg) {
                    cardImage(avatarURL, size: CGSize(width: avatarSize, height: avatarSize), liveType: currentLiveModel.liveType)
                        .placeholder { avatarFallback }
                        .resizable()
                        .scaledToFill()
                } else {
                    avatarFallback
                }
            }
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(Circle())
            .overlay {
                Circle().strokeBorder(.white.opacity(isFocused ? 0.8 : 0), lineWidth: 1 / max(1, displayScale))
            }

            VStack(alignment: .leading, spacing: TVLayout.roomTitleSpacing) {
                Text(verbatim: isPlaylist || isDirect ? currentLiveModel.roomTitle.orDash : currentLiveModel.userName.orDash)
                    .font(TVTypography.cardTitle)
                    .opacity(isFocused ? 1 : 0.88)
                    .lineLimit(1)
                Group {
                    if isDirect {
                        Text(verbatim: DirectStreamPlatformIdentity.displayName)
                    } else if isPlaylist {
                        Text(currentLiveModel.userName.orDash)
                    } else if historySelection == nil {
                        TranslatedRoomTitle(currentLiveModel.roomTitle.orDash)
                    } else {
                        Text(currentLiveModel.roomTitle.orDash)
                    }
                }
                .font(historySelection != nil ? TVTypography.cardMeta.monospacedDigit() : TVTypography.cardMeta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .offset(y: isFocused && !reduceMotion ? TVLayout.roomFocusOffset : 0)
        .padding(.bottom, TVLayout.roomFocusOffset)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }

    // MARK: - 播放列表台标

    /// 直链和播放列表频道没有直播截图，使用台标或标题首字。
    private func playlistLogoCover(_ model: LiveModel) -> some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let url = URL(string: model.roomCover), !model.roomCover.isEmpty {
                let inset = coverSize.height * 0.18
                cardImage(
                    url,
                    size: CGSize(width: coverSize.width - 2 * inset, height: coverSize.height - 2 * inset),
                    liveType: model.liveType
                )
                    .placeholder { playlistMonogram(model, size: coverSize.height * 0.4) }
                    .resizable()
                    .scaledToFit()
                    .padding(inset)
            } else {
                playlistMonogram(model, size: coverSize.height * 0.4)
            }
        }
        .frame(width: coverSize.width, height: coverSize.height)
    }

    private func playlistMonogram(_ model: LiveModel, size: CGFloat) -> some View {
        Text(PlaylistIconCache.monogram(for: model.roomTitle))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    // MARK: - 子视图组件

    /// 占位图
    private var placeholderImage: some View {
        Image("placeholder")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: coverSize.width, height: coverSize.height)
    }

    /// 头像兜底（URL 空 / 加载失败）
    private var avatarFallback: some View {
        Circle()
            .fill(Color.gray.opacity(0.3))
            .overlay(
                Image(systemName: "person.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundColor(.white.opacity(0.7))
                    .padding(6)
            )
    }

    var isMixedPlatformList: Bool {
        switch liveViewModel.roomListType {
        case .live: false
        case .search: liveViewModel.liveType == .placeholder
        case .favorite, .history: true
        }
    }

    func coverBadges(for room: LiveModel) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if showsPinAction, room.pinnedAt != nil {
                Image(systemName: "pin.fill")
                    .font(TVTypography.badge)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.58), in: Circle())
                    .accessibilityLabel("已置顶")
            }
            if showsPlatformBadge, isMixedPlatformList, room.liveType != .placeholder {
                Text(LiveParseTools.getLivePlatformName(room.liveType))
                    .font(TVTypography.cardMeta)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(.black.opacity(0.62), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(10)
        .allowsHitTesting(false)
    }

    private func watchedCountBadge(count: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "eye.fill")
                .font(.system(size: 16))
            Text(count.formatWatchedCount())
                .font(TVTypography.cardMeta.monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            LinearGradient(colors: [.black.opacity(0.54), .black.opacity(0.72)], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }
}

/// 按钮标签收到原生焦点变化，按钮外的主播信息只更新本张卡片。
struct CardCoverFocusObserver: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    let onChange: @MainActor (Bool) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: isFocused, initial: true) { _, focused in
            onChange(focused)
        }
    }
}
