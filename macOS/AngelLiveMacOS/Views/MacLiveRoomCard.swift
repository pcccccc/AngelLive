import SharedAssets
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import Kingfisher
import Pow

// MARK: - 直播间卡片
struct LiveRoomCard: View {
    let room: LiveModel
    let showsCoverBadge: Bool
    let maximumCardWidth: CGFloat
    let isFavoritedOverride: Bool?
    let onRemoveFromHistory: (@MainActor () -> Void)?
    let onEditBookmark: (@MainActor (StreamBookmark) -> Void)?
    let onDeleteBookmark: (@MainActor (StreamBookmark) -> Void)?
    let subtitle: String?
    let allowsFavoriteActions: Bool

    @Environment(AppFavoriteModel.self) var favoriteModel
    @Environment(ToastManager.self) var toastManager
    @Environment(\.displayScale) var displayScale
    @State var isFavoriteLoading = false
    @State var isFavoriteAnimating = false

    init(
        room: LiveModel,
        maximumCardWidth: CGFloat = PlatformGridDensity.standard.macLiveRoomCardWidths.upperBound,
        showsCoverBadge: Bool = false,
        isFavoritedOverride: Bool? = nil,
        onRemoveFromHistory: (@MainActor () -> Void)? = nil,
        onEditBookmark: (@MainActor (StreamBookmark) -> Void)? = nil,
        onDeleteBookmark: (@MainActor (StreamBookmark) -> Void)? = nil,
        subtitle: String? = nil,
        allowsFavoriteActions: Bool = true
    ) {
        self.room = room
        self.maximumCardWidth = maximumCardWidth
        self.showsCoverBadge = showsCoverBadge
        self.isFavoritedOverride = isFavoritedOverride
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onEditBookmark = onEditBookmark
        self.onDeleteBookmark = onDeleteBookmark
        self.subtitle = subtitle
        self.allowsFavoriteActions = allowsFavoriteActions
    }

    var isFavorited: Bool {
        isFavoritedOverride ?? favoriteModel.isFavorited(room: room)
    }

    var isDirectStream: Bool {
        DirectStreamPlatformIdentity.isDirectStream(room.liveType)
    }

    var coverURL: URL? {
        guard !room.roomCover.isEmpty, let url = URL(string: room.roomCover) else { return nil }
        return url
    }

    func cardImage(_ url: URL) -> KFImage {
        KFImage.pluginURL(url, liveType: room.liveType)
            .loadDiskFileSynchronously(false)
            .backgroundDecode()
            .cancelOnDisappear(true)
    }

    var body: some View {
        Group {
            if let channel = room.playlistChannel {
                PlaylistChannelContent(channel: channel, logo: room.roomCover, width: maximumCardWidth) { guide, artwork in
                    MacPlaylistCard(name: room.roomTitle, group: room.userName, guide: guide, artwork: artwork,
                                    badge: PlaylistCardGuide.badge(quality: room.badgeText,
                                                                   offline: room.liveState == LiveState.close.rawValue))
                }
                .id(channel)
            } else {
                standardCard
            }
        }
        .overlay {
            if isFavoriteLoading {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.ultraThinMaterial)
                    ProgressView()
                }
            }
        }
        .changeEffect(
            .spray(origin: UnitPoint(x: 0.5, y: 0.3)) {
                Image(systemName: isFavorited ? "heart.fill" : "heart.slash.fill")
                    .foregroundStyle(.red)
            }, value: isFavoriteAnimating
        )
        .contextMenu {
            let saved = allowsFavoriteActions && isFavorited
            if room.liveType != .placeholder {
                Button {
                    Task { await refreshLiveStatus() }
                } label: {
                    Label("刷新直播状态", kubaiMenuIcon: .rotateCw, displayScale: displayScale)
                }
            }
            if allowsFavoriteActions && !saved {
                Button {
                    Task { await addFavorite() }
                } label: {
                    Label("收藏", kubaiMenuIcon: .heart, variant: .fill, displayScale: displayScale)
                }
            }
            if room.liveType != .placeholder {
                Button {
                    MacRoomOriginalLink.copy(for: room, toastManager: toastManager)
                } label: {
                    Label("复制原链接", kubaiMenuIcon: .copy, displayScale: displayScale)
                }
                .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
            }
            if saved {
                Button(role: .destructive) {
                    Task { await removeFavorite() }
                } label: {
                    Label("取消收藏", kubaiMenuIcon: .heart, displayScale: displayScale)
                }
            }
            if isDirectStream, let onEditBookmark, let onDeleteBookmark,
               let bookmark = StreamBookmarkService.shared.bookmark(id: room.roomId) {
                Divider()
                Button("编辑直链…") { onEditBookmark(bookmark) }
                Button("删除直链…", role: .destructive) { onDeleteBookmark(bookmark) }
            }
            if let callback = onRemoveFromHistory {
                Divider()
                Button(role: .destructive, action: callback) {
                    Label("删除历史记录", kubaiMenuIcon: .trash, displayScale: displayScale)
                }
                .accessibilityIdentifier("history.remove")
            }
        }
    }

    /// 播放列表（IPTV）频道没有直播截图：台标按比例完整显示在中性底色上，无台标时显示首字。
    private var standardCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            coverView
                .clipShape(RoundedRectangle(cornerRadius: AppConstants.CornerRadius.lg))

            HStack(spacing: 8) {
                if isPlaylistRoom || isDirectStream {
                    ZStack {
                        Circle().fill(Color(nsColor: .quaternarySystemFill))
                        if isDirectStream {
                            directStreamIcon(size: 13)
                        } else if let url = URL(string: room.userHeadImg), !room.userHeadImg.isEmpty {
                            cardImage(url)
                                .setProcessor(DownsamplingImageProcessor(size: CGSize(width: 48, height: 48)))
                                .placeholder { logoMonogram(size: 13) }
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(5)
                        } else {
                            logoMonogram(size: 13)
                        }
                    }
                    .frame(width: 32, height: 32)
                    .clipShape(Circle())
                } else {
                    RemoteAvatarView(url: URL(string: room.userHeadImg), size: 32, liveType: room.liveType) {
                        Circle()
                            .fill(Color.gray.opacity(0.3))
                            .overlay(
                                Image(systemName: "person.fill")
                                    .resizable()
                                    .scaledToFit()
                                    .foregroundStyle(.white.opacity(0.8))
                                    .padding(4)
                            )
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if isPlaylistRoom || isDirectStream {
                            Text(verbatim: room.roomTitle.orDash)
                        } else {
                            TranslatedRoomTitle(room.roomTitle.orDash)
                        }
                    }
                    .font(.subheadline.bold())
                    .foregroundColor(.primary)
                    .lineLimit(1)

                    Text(subtitle ?? (isDirectStream ? DirectStreamPlatformIdentity.displayName : room.userName.orDash))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
        }
    }

    var isPlaylistRoom: Bool {
        PlaylistPlatformIdentity.isPlaylist(room.liveType)
    }

    var logoCoverView: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle()
                    .fill(Color(nsColor: .quaternarySystemFill))
                if isDirectStream {
                    directStreamIcon(size: geometry.size.height * 0.4)
                } else if let coverURL {
                    cardImage(coverURL)
                        .setProcessor(DownsamplingImageProcessor(size: coverDownsampleSize))
                        .scaleFactor(displayScale)
                        .placeholder { logoMonogram(size: geometry.size.height * 0.4) }
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(geometry.size.height * 0.18)
                } else {
                    logoMonogram(size: geometry.size.height * 0.4)
                }
            }
        }
        .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
    }

    func directStreamIcon(size: CGFloat) -> some View {
        Image(systemName: MacPlatformIconProvider.directStreamSymbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    func logoMonogram(size: CGFloat) -> some View {
        Text(PlaylistIconCache.monogram(for: room.roomTitle))
            .font(.system(size: max(size, 12), weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    var coverView: some View {
        if isPlaylistRoom || isDirectStream {
            logoCoverView
        } else {
            standardCoverView
        }
    }

    var standardCoverView: some View {
        Group {
            if let coverURL {
                // 使用稳定的处理器尺寸，避免 LazyVGrid 滚动时 GeometryReader 的细微尺寸变化
                // 生成新缓存键并让图片在占位图与结果之间反复切换。
                cardImage(coverURL)
                    .setProcessor(
                        DownsamplingImageProcessor(size: CGSize(width: 80, height: 45))
                        |> BlurImageProcessor(blurRadius: 8)
                    )
                    .scaleFactor(displayScale)
                    .placeholder {
                        placeholderCover()
                    }
                    .resizable()
                    .overlay(
                        // 按网格允许的最大卡片尺寸解码，兼顾清晰度和稳定内存占用。
                        cardImage(coverURL)
                            .setProcessor(DownsamplingImageProcessor(size: coverDownsampleSize))
                            .scaleFactor(displayScale)
                            .placeholder {
                                placeholderCover()
                            }
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    )
            } else {
                placeholderCover()
            }
        }
        .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
    }

    var coverDownsampleSize: CGSize {
        let headroom: CGFloat = 1.25
        return CGSize(
            width: maximumCardWidth * headroom,
            height: maximumCardWidth / CGFloat(AppConstants.AspectRatio.pic) * headroom
        )
    }

    func placeholderCover() -> some View {
        ZStack {
            Rectangle()
                .fill(AppConstants.Colors.placeholderGradient())
            Image("placeholder")
                .resizable()
                .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
                .opacity(0.7)
        }
        .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
    }

    @MainActor
    func refreshLiveStatus() async {
        let result = await favoriteModel.refreshRoom(room)
        if result.succeeded {
            let statusText = result.updatedRoom.liveState == LiveState.live.rawValue ? "正在直播" : "暂未开播"
            toastManager.show(kubaiIcon: .circleCheck, message: "状态已更新：\(statusText)", type: .success)
        } else {
            toastManager.show(kubaiIcon: .circleAlert, message: "刷新直播状态失败", type: .error)
        }
    }

    @MainActor
    func addFavorite() async {
        guard !isFavoriteLoading else { return }
        isFavoriteLoading = true
        defer { isFavoriteLoading = false }

        do {
            try await favoriteModel.addFavorite(room: room)
            isFavoriteAnimating.toggle()
            toastManager.show(kubaiIcon: .heart, message: "收藏成功", type: .success)
        } catch {
            let syncError = FavoriteService.syncError(for: error)
            toastManager.show(kubaiIcon: .circleAlert, message: "收藏失败：\(syncError.displayText)", type: .error)
            Logger.warning("收藏失败，错误码 \(syncError.code)", category: .favorite)
        }
    }

    @MainActor
    func removeFavorite() async {
        guard !isFavoriteLoading else { return }
        isFavoriteLoading = true
        defer { isFavoriteLoading = false }

        do {
            try await favoriteModel.removeFavoriteRoom(room: room)
            isFavoriteAnimating.toggle()
            toastManager.show(kubaiIcon: .heart, message: "已取消收藏", type: .info)
        } catch {
            let syncError = FavoriteService.syncError(for: error)
            toastManager.show(kubaiIcon: .circleAlert, message: "取消收藏失败：\(syncError.displayText)", type: .error)
            Logger.warning("取消收藏失败，错误码 \(syncError.code)", category: .favorite)
        }
    }
}

#Preview {
    PlatformDetailView()
        .environment(PlatformDetailViewModel(platform: Platformdescription(
            title: "测试平台",
            pluginId: "preview",
            bigPic: "test",
            smallPic: "test",
            descripiton: "测试描述",
            liveType: .placeholder
        )))
}
