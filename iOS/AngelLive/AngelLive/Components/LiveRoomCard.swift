//
//  LiveRoomCard.swift
//  AngelLive
//
//  Created by pangchong on 10/20/25.
//

import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

extension LiveModel {
    nonisolated var isDirectStreamRoom: Bool {
        DirectStreamPlatformIdentity.isDirectStream(liveType)
    }

    @MainActor fileprivate var savedStreamBookmark: StreamBookmark? {
        guard isDirectStreamRoom else { return nil }
        return StreamBookmarkService.shared.bookmark(id: roomId)
    }
}

extension StreamBookmarkService {
    /// Playback updates recency too. Keep the visible grid and its zoom sources in place for those updates.
    var roomTitlesByID: [String: String] {
        Dictionary(bookmarks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }
}

extension Array where Element == LiveModel {
    /// LiveModel equality only covers identity. A card and its actions also
    /// depend on the displayed metadata, streamer identity and current state.
    nonisolated func matchesRoomListContent(_ other: Self) -> Bool {
        elementsEqual(other) { lhs, rhs in
            lhs == rhs && lhs.userName == rhs.userName && lhs.userId == rhs.userId
                && lhs.roomTitle == rhs.roomTitle && lhs.roomCover == rhs.roomCover
                && lhs.userHeadImg == rhs.userHeadImg && lhs.liveState == rhs.liveState
                && lhs.liveWatchedCount == rhs.liveWatchedCount
                && lhs.badgeText == rhs.badgeText && lhs.episodeSummary == rhs.episodeSummary
                && lhs.rating == rhs.rating && lhs.year == rhs.year && lhs.isCompleted == rhs.isCompleted
        }
    }

    /// Favorites and history keep their own membership. Unmatched legacy IDs stay playable.
    @MainActor func refreshingDirectStreamTitles() -> Self {
        guard contains(where: \.isDirectStreamRoom) else { return self }
        let saved = Dictionary(StreamBookmarkService.shared.bookmarks.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        return map { room in
            guard room.isDirectStreamRoom, let bookmark = saved[room.roomId],
                  room.roomTitle != bookmark.title || room.userName != bookmark.title else { return room }
            var refreshed = LiveModel.directStream(from: bookmark)
            refreshed.identityUpdatedAt = room.identityUpdatedAt
            refreshed.pinnedAt = room.pinnedAt
            refreshed.liveState = room.liveState
            return refreshed
        }
    }
}

struct LiveRoomDensityToolbarMenu: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let densityIdiom: PlatformDeviceIdiom = horizontalSizeClass == .regular ? .pad : .phone
        let store = PlatformAppearanceStore.shared
        let densityBinding = Binding(
            get: { store.liveRoomDensity(for: densityIdiom) },
            set: { store.updateLiveRoomDensity($0, for: densityIdiom) }
        )

        Menu {
            Picker("卡片尺寸", selection: densityBinding) {
                Label("舒展", systemImage: "rectangle.grid.1x2").tag(PlatformGridDensity.comfortable)
                Label("标准", systemImage: "square.grid.2x2").tag(PlatformGridDensity.standard)
                Label("紧凑", systemImage: "square.grid.3x2").tag(PlatformGridDensity.compact)
            }
        } label: {
            Label {
                Text("卡片尺寸")
            } icon: {
                KubaiMenuTemplateImages.shared.image(.layoutGrid, displayScale: displayScale)
            }
        }
        .accessibilityLabel("卡片尺寸")
        .accessibilityValue(Text(store.liveRoomDensity(for: densityIdiom).appearanceTitle))
        .accessibilityIdentifier("liveroom.density.menu")
    }
}

extension AppConstants.AspectRatio {
    static func cardTitleFont(compact: Bool, dynamicTypeSize: DynamicTypeSize) -> Font {
        if compact { return .caption.weight(.semibold) }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return Font(cardTitleFont(compatibleWith: traits))
    }

    static func cardHeight(width: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return cardHeight(width: width, traitCollection: traits)
    }
}

/// 卡片点击时的直播状态检查策略
enum LiveCheckMode {
    /// 直接进入，不判断（房间列表 — 都是在播的）
    case none
    /// 用本地 liveState 判断（收藏、搜索）
    case local
    /// 异步请求 API 查询（历史记录）
    case remote
}

struct LiveRoomCard: View {
    enum Presentation {
        case standard
        case home

        func usesCompactLayout(width: CGFloat) -> Bool {
            self == .standard && width < AppConstants.AspectRatio.compactCardWidthThreshold
        }

        func titleFont(compact: Bool, dynamicTypeSize: DynamicTypeSize) -> Font {
            if self == .home { return .subheadline.bold() }
            return AppConstants.AspectRatio.cardTitleFont(compact: compact, dynamicTypeSize: dynamicTypeSize)
        }
    }

    let room: LiveModel
    let width: CGFloat?
    /// 用于选择信息布局。UIKit 宿主仍由 cell 的四边约束决定实际尺寸。
    let referenceWidth: CGFloat?
    let liveCheckMode: LiveCheckMode
    let category: RoomSwitcherCategory
    let showsCoverBadge: Bool
    let subtitle: String?
    let presentation: Presentation
    let recommendationReason: String?
    let transitionSourceID: String?
    /// 可选的删除回调（用于历史记录）
    var onDelete: (() -> Void)? = nil
    /// 是否禁用 SwiftUI 自身的 tap gesture(由 cell 设置为 true)。
    /// hostingView 内的 SwiftUI gesture recognizer 跟 UICollectionView 自己的 tap recognizer 会竞争,
    /// 在 UIHostingController-in-cell 这种场景下 SwiftUI 经常输,导致两个都不触发。
    /// cell-based 路径(RoomList/Favorite/History)由 UICollectionView 的 didSelectItemAt 接管 tap。
    var disableTapGesture: Bool = false
    var hasNavigationStack = true
    /// 本地导航状态 - 仅在没有外部导航状态时使用
    @State private var localNavigationState = LiveRoomNavigationState()
    /// 本地 Namespace - 仅在没有外部 Namespace 时使用
    @Namespace private var localNamespace
    /// 正在查询直播状态中
    @State private var isCheckingLiveState = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.presentToast) private var presentToast
    /// 外部导航状态 - 用于解决 PiP 导航状态丢失问题
    @Environment(\.liveRoomNavigationState) private var externalNavigationState
    /// 外部 Namespace - 用于保持 zoom 过渡动画
    @Environment(\.roomTransitionNamespace) private var externalNamespace

    /// 使用外部 Namespace（如果有），否则使用本地
    private var namespace: Namespace.ID {
        externalNamespace ?? localNamespace
    }

    private var resolvedTransitionSourceID: String {
        transitionSourceID ?? room.id
    }

    private var isCompactLayout: Bool {
        presentation.usesCompactLayout(width: referenceWidth ?? width ?? 200)
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: isCompactLayout ? 10 : AppConstants.CornerRadius.lg, style: .continuous)
    }

    /// 是否使用外部导航（外部状态存在时使用外部导航）
    private var useExternalNavigation: Bool {
        externalNavigationState != nil
    }

    private func openPlayer() {
        (externalNavigationState ?? localNavigationState).navigate(
            to: room, category: category, transitionSourceID: resolvedTransitionSourceID, hasNavigationStack: hasNavigationStack
        )
    }

    private var coverURL: URL? {
        guard !room.roomCover.isEmpty, let url = URL(string: room.roomCover) else { return nil }
        return url
    }

    private var avatarURL: URL? {
        guard !room.userHeadImg.isEmpty, let url = URL(string: room.userHeadImg) else { return nil }
        return url
    }

    init(
        room: LiveModel,
        width: CGFloat? = nil,
        referenceWidth: CGFloat? = nil,
        liveCheckMode: LiveCheckMode = .local,
        category: RoomSwitcherCategory = .init(),
        showsCoverBadge: Bool = false,
        subtitle: String? = nil,
        presentation: Presentation = .standard,
        recommendationReason: String? = nil,
        disableTapGesture: Bool = false,
        transitionSourceID: String? = nil
    ) {
        self.room = room
        self.width = width
        self.referenceWidth = referenceWidth
        self.liveCheckMode = liveCheckMode
        self.category = category
        self.showsCoverBadge = showsCoverBadge
        self.subtitle = subtitle
        self.presentation = presentation
        self.recommendationReason = recommendationReason
        self.disableTapGesture = disableTapGesture
        self.transitionSourceID = transitionSourceID
    }

    // 判断是否正在直播
    // liveState 为 nil 或无法解析时视为在播（房间列表本身就是在播列表）
    // 只有明确为 close 时才判定下播
    private var isLive: Bool {
        guard let liveState = room.liveState,
              let state = LiveState(rawValue: liveState) else { return true }
        return state != .close
    }

    // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//    private var badgeLiveState: LiveState {
//        guard let liveState = room.liveState, let state = LiveState(rawValue: liveState) else {
//            return .live
//        }
//        return state
//    }
//
//    private var liveStatusText: String {
//        switch badgeLiveState {
//        case .live:
//            return "直播中"
//        case .close:
//            return "已下播"
//        case .video:
//            return "回放中"
//        case .unknow:
//            return "待确认"
//        }
//    }

    var body: some View {
        Group {
            // disableTapGesture=true 时不挂 onTapGesture,把 tap 让给外层 UICollectionView 的 didSelectItemAt
            // (cell-based 场景 SwiftUI gesture 跟 UICollectionView tap 抢路会两边都不触发)。
            let baseContent = cardContent
                .overlay {
                    if isCheckingLiveState {
                        ZStack {
                            cardShape
                                .fill(.black.opacity(0.3))
                            ProgressView()
                                .tint(.white)
                        }
                    }
                }
                .contentShape(Rectangle())

            // 首页 Button 和 UICollectionView 同时接管点击与长按，卡片只提供内容。
            if disableTapGesture {
                baseContent
            } else {
                let tappable = baseContent
                    .onTapGesture { handleTap() }
                    .liveRoomCardContextMenu(for: room, onDelete: onDelete)
                if useExternalNavigation {
                    tappable
                } else {
                    tappable
                        .roomPlayerPushDestination(localNavigationState, destination: localPlayer)
                        .roomPlayerZoomCover(localNavigationState, namespace: namespace, destination: localPlayer)
                }
            }
        }
    }

    private func localPlayer(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route)
            .roomEntryTransition(route.animation)
            .tabBarHidden()
    }

    private func handleTap() {
        if room.isDirectStreamRoom || VodRouting.declaresVod(room) || ShortDramaRouting.isShortDrama(room) {
            openPlayer()
            return
        }
        switch liveCheckMode {
        case .none:
            // 房间列表：直接进入，不判断
            openPlayer()
        case .local:
            // 收藏/搜索：用本地 liveState 判断
            if isLive {
                openPlayer()
            } else {
                presentToast(ToastValue(icon: Image(systemName: "tv.slash"), message: "主播已下播"))
            }
        case .remote:
            // 历史记录：异步请求 API 查询直播状态
            guard !isCheckingLiveState else { return }
            Task {
                isCheckingLiveState = true
                defer { isCheckingLiveState = false }
                do {
                    let state = try await ApiManager.getCurrentRoomLiveState(
                        roomId: room.roomId,
                        userId: room.userId,
                        liveType: room.liveType
                    )
                    if state == .live {
                        openPlayer()
                    } else {
                        presentToast(ToastValue(icon: Image(systemName: "tv.slash"), message: "主播已下播"))
                    }
                } catch {
                    // 查询失败仍放行，让播放页自行处理
                    openPlayer()
                }
            }
        }
    }

    @ViewBuilder
    private var cardContent: some View {
        let content = VStack(alignment: .leading, spacing: LiveRoomCardMetrics.infoSpacing) {
            cardCover
            roomInfo
        }
        if presentation == .home {
            content.frame(width: width, alignment: .topLeading)
        } else {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .frame(
                    width: width,
                    height: width.map { AppConstants.AspectRatio.cardHeight(width: $0, dynamicTypeSize: dynamicTypeSize) },
                    alignment: .topLeading
                )
        }
    }

    private var cardCover: some View {
        Group {
            if presentation == .home {
                coverView
                    .frame(height: width.map { $0 / AppConstants.AspectRatio.pic })
                    .cornerRadius(AppConstants.CornerRadius.lg)
                    .clipped()
            } else {
                coverView
                    .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
                    .clipShape(cardShape)
            }
        }
        // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//        .overlay(alignment: .topTrailing) {
//            if showsCoverBadge {
//                coverInfoBadge
//                    .padding(6)
//            }
//        }
        .background {
            if #available(iOS 18.0, *) {
                RoomPlayerZoomSource(id: resolvedTransitionSourceID, namespace: namespace)
                    .accessibilityHidden(true)
            }
        }
    }

    private var roomInfo: some View {
        HStack(alignment: .top, spacing: 8) {
            if !isCompactLayout {
                avatarView
                    .frame(width: LiveRoomCardMetrics.avatarSize, height: LiveRoomCardMetrics.avatarSize)
                    .clipShape(Circle())
            }

            VStack(alignment: .leading, spacing: LiveRoomCardMetrics.metadataSpacing) {
                Group {
                    if room.isDirectStreamRoom {
                        Text(verbatim: room.roomTitle.orDash)
                    } else {
                        TranslatedRoomTitle(room.roomTitle.orDash)
                    }
                }
                .font(presentation.titleFont(compact: isCompactLayout, dynamicTypeSize: dynamicTypeSize))
                .foregroundStyle(AppConstants.Colors.primaryText)
                .lineLimit(presentation == .home ? 2 : 1)
                .fixedSize(horizontal: false, vertical: presentation == .home)

                Text(displaySubtitle)
                    .font(isCompactLayout ? .caption2 : .caption)
                    .foregroundStyle(AppConstants.Colors.secondaryText)
                    .lineLimit(1)

                if presentation == .home,
                   let reason = recommendationReason?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !reason.isEmpty, reason != room.userName {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(AppConstants.Colors.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: presentation == .home ? nil : .infinity, alignment: .leading)

            if presentation == .home {
                Spacer()
            }
        }
    }

    private var displaySubtitle: String {
        if room.isDirectStreamRoom { return DirectStreamPlatformIdentity.displayName }
        if presentation == .home { return room.userName.orDash }
        guard let subtitle, !subtitle.isEmpty else { return room.userName.orDash }
        return subtitle
    }

    // MARK: - 子视图

    // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//    private var coverInfoBadge: some View {
//        HStack(spacing: 6) {
//            platformBadgeIcon
//
//            Text(liveStatusText)
//                .font(.caption2.weight(.medium))
//                .foregroundStyle(.white)
//                .lineLimit(1)
//        }
//        .padding(.horizontal, 7)
//        .padding(.vertical, 4)
//        .background(Color.black.opacity(0.58))
//        .clipShape(Capsule(style: .continuous))
//    }
//
//    @ViewBuilder
//    private var platformBadgeIcon: some View {
//        if let image = PlatformIconProvider.tabImage(for: room.liveType) {
//            Image(uiImage: image)
//                .resizable()
//                .scaledToFit()
//                .frame(width: 12, height: 12)
//                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
//        } else {
//            Image(systemName: "dot.radiowaves.left.and.right")
//                .font(.caption2.weight(.bold))
//                .foregroundStyle(.white.opacity(0.92))
//                .frame(width: 12, height: 12)
//        }
//    }

    /// 原生来源没有直播截图，复用台标的封面与头像布局。
    private var usesLogoCover: Bool {
        room.isDirectStreamRoom || PlaylistPlatformIdentity.isPlaylist(room.liveType)
    }

    /// 台标封面：中性底色上按比例完整显示台标，不裁切；无台标时显示频道名首字。
    private var logoCoverView: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle()
                    .fill(AppConstants.Colors.secondaryBackground)
                if let url = coverURL {
                    KFImage.pluginURL(url, liveType: room.liveType)
                        .visibleContentLoadingPolicy()
                        .setProcessor(DownsamplingImageProcessor(size: coverDownsampleSize(for: geometry.size)))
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

    private func logoMonogram(size: CGFloat) -> some View {
        Group {
            if room.isDirectStreamRoom {
                Image(systemName: PlatformIconProvider.directStreamSymbol)
            } else {
                Text(PlaylistIconCache.monogram(for: room.roomTitle))
            }
        }
        .font(.system(size: max(size, 12), weight: .semibold))
        .foregroundStyle(AppConstants.Colors.secondaryText)
        .accessibilityHidden(true)
    }

    /// 封面图容器：有 URL 时双层 KFImage（模糊背景 + 清晰前景，不变形），失败或无 URL 时用本地占位
    @ViewBuilder
    private var coverView: some View {
        if usesLogoCover {
            logoCoverView
        } else {
            standardCoverView
        }
    }

    private var standardCoverView: some View {
        GeometryReader { geometry in
            let targetSize = coverDownsampleSize(for: geometry.size)

            Group {
                if let url = coverURL {
                    // 背景模糊层：模糊在缓存时预处理，避免滚动时 GPU 实时模糊（减少 offscreen passes）
                    KFImage.pluginURL(url, liveType: room.liveType)
                        .visibleContentLoadingPolicy()
                        .setProcessor(
                            DownsamplingImageProcessor(size: CGSize(width: 80, height: 45))
                            |> BlurImageProcessor(blurRadius: 8)
                        )
                        .scaleFactor(displayScale)
                        .placeholder {
                            Rectangle()
                                .fill(AppConstants.Colors.placeholderGradient())
                        }
                        .resizable()
                        .overlay(
                            // 前景层按卡片实际显示尺寸解码，保留少量余量，避免完整解码原图占用内存。
                            KFImage.pluginURL(url, liveType: room.liveType)
                                .visibleContentLoadingPolicy()
                                .setProcessor(DownsamplingImageProcessor(size: targetSize))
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
        }
    }

    /// Kingfisher 的 DownsamplingImageProcessor 接收点数，内部会结合 scaleFactor 生成物理像素。
    /// 额外保留 25% 尺寸余量，兼顾转场、缩放和高密度屏幕下的清晰度。
    private func coverDownsampleSize(for size: CGSize) -> CGSize {
        guard size.width > 1, size.height > 1 else {
            return CGSize(width: 240, height: 135)
        }

        let headroom: CGFloat = 1.25
        return CGSize(
            width: size.width * headroom,
            height: size.height * headroom
        )
    }

    /// 头像：无效 URL 时展示占位；播放列表频道显示台标。
    private var avatarView: some View {
        Group {
            if usesLogoCover {
                ZStack {
                    Circle().fill(AppConstants.Colors.secondaryBackground)
                    if let url = avatarURL {
                        KFImage.pluginURL(url, liveType: room.liveType)
                            .visibleContentLoadingPolicy()
                            .setProcessor(DownsamplingImageProcessor(size: CGSize(width: 48, height: 48)))
                            .scaleFactor(displayScale)
                            .placeholder { logoMonogram(size: 13) }
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(5)
                    } else {
                        logoMonogram(size: 13)
                    }
                }
            } else if let url = avatarURL {
                KFImage.pluginURL(url, liveType: room.liveType)
                    .visibleContentLoadingPolicy()
                    .setProcessor(DownsamplingImageProcessor(size: CGSize(width: 48, height: 48)))
                    .scaleFactor(displayScale)
                    .placeholder { avatarPlaceholder }
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                avatarPlaceholder
            }
        }
    }

    private var avatarPlaceholder: some View {
        Circle()
            .fill(Color.gray.opacity(0.2))
            .overlay(
                KubaiLineIcon(.userRound, progress: 0, size: 18, strokeWidth: 2.0, variant: .fill,
                              color: .white.opacity(0.8))
                    .accessibilityHidden(true)
            )
    }

    private func placeholderCover() -> some View {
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

}

extension View {
    func liveRoomCardContextMenu(for room: LiveModel, onDelete: (() -> Void)? = nil) -> some View {
        modifier(LiveRoomCardContextMenu(room: room, onDelete: onDelete))
    }
}

extension RoomOriginalLinkMenu {
    fileprivate static let deleteStreamMessage = "删除后，使用这条直链的收藏和历史记录可能无法播放。"

    func addingDirectStreamActions(
        to actions: [UIAction], for room: LiveModel, presenter: UIViewController?, toast: ((ToastValue) -> Void)?
    ) -> [UIAction] {
        guard let presenter, let bookmark = room.savedStreamBookmark else { return actions }
        var items = actions
        let edit = UIAction(title: "编辑直链", image: actionImage(.pencil)) { [weak presenter] _ in
            guard let current = room.savedStreamBookmark else { return }
            let editor = NavigationStack { DirectStreamEditorView(bookmark: current) }
                .arcLoadingStyle()
                .appWindowContext()
            let controller = UIHostingController(rootView: editor)
            controller.modalPresentationStyle = .pageSheet
            presenter?.present(controller, animated: true)
        }
        let firstDestructive = items.firstIndex { $0.attributes.contains(.destructive) } ?? items.endIndex
        items.insert(edit, at: firstDestructive)
        items.append(UIAction(title: "删除直链", image: actionImage(.trash), attributes: .destructive) { [weak presenter] _ in
            let alert = UIAlertController(title: "删除直链", message: Self.deleteStreamMessage, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
                removeStream(bookmark, toast: toast)
            })
            presenter?.present(alert, animated: true)
        })
        return items
    }

    fileprivate func removeStream(_ bookmark: StreamBookmark, toast: ((ToastValue) -> Void)?) {
        Task {
            guard let current = StreamBookmarkService.shared.bookmark(id: bookmark.id) else {
                toast?(self.toast(.circleAlert, message: "这条直链已被删除。"))
                return
            }
            guard current.title == bookmark.title, current.url == bookmark.url else {
                toast?(self.toast(.circleAlert, message: "这条直链已更新，请重新打开后再试。"))
                return
            }
            await StreamBookmarkService.shared.remove(current)
            if let error = StreamBookmarkService.shared.syncError {
                toast?(self.toast(.circleAlert, message: error))
            }
        }
    }
}

private struct LiveRoomCardContextMenu: ViewModifier {
    let room: LiveModel
    let onDelete: (() -> Void)?
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.presentToast) private var presentToast
    @Environment(\.displayScale) private var displayScale
    @State private var editingBookmark: StreamBookmark?
    @State private var deletingBookmark: StreamBookmark?

    private var menu: RoomOriginalLinkMenu { RoomOriginalLinkMenu(displayScale: displayScale) }

    func body(content: Content) -> some View {
        let card = content.contextMenu { menuItems }.menuOrder(.fixed)
        if room.isDirectStreamRoom {
            card
                .sheet(item: $editingBookmark) { bookmark in
                    NavigationStack { DirectStreamEditorView(bookmark: bookmark) }
                }
                .alert("删除直链", isPresented: Binding(
                    get: { deletingBookmark != nil },
                    set: { if !$0 { deletingBookmark = nil } }
                ), presenting: deletingBookmark) { bookmark in
                    Button("取消", role: .cancel) {}
                    Button("删除", role: .destructive) {
                        menu.removeStream(bookmark) { presentToast($0) }
                    }
                } message: { _ in
                    Text(RoomOriginalLinkMenu.deleteStreamMessage)
                }
        } else {
            card
        }
    }

    @ViewBuilder private var menuItems: some View {
        let saved = favoriteModel.isFavorited(room: room)
        let bookmark = room.savedStreamBookmark
        if !saved {
            Button {
                Task {
                    await addFavorite()
                }
            } label: {
                Label("收藏", kubaiMenuIcon: .heart, variant: .fill, displayScale: displayScale)
            }
        }

        if let bookmark {
            Button {
                editingBookmark = bookmark
            } label: {
                Label("编辑直链", kubaiMenuIcon: .pencil, displayScale: displayScale)
            }
        }

        menu.button(for: room) { presentToast($0) }

        if saved {
            Button(role: .destructive) {
                Task {
                    await removeFavorite()
                }
            } label: {
                Label("取消收藏", kubaiMenuIcon: .heart, displayScale: displayScale)
            }
        }

        // 删除历史记录选项（仅在提供 onDelete 回调时显示）
        if let onDelete = onDelete {
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除记录", kubaiMenuIcon: .trash, displayScale: displayScale)
            }
        }
        if let bookmark {
            Button(role: .destructive) {
                deletingBookmark = bookmark
            } label: {
                Label("删除直链", kubaiMenuIcon: .trash, displayScale: displayScale)
            }
        }
    }

    @MainActor
    private func addFavorite() async {
        do {
            try await favoriteModel.addFavorite(room: room)

            // 本地优先:收藏已成功;若云端同步失败,非阻塞提示原因+码。
            if favoriteModel.favoriteICloudSyncEnabled, let syncError = favoriteModel.lastSyncError {
                presentToast(menu.toast(.cloud, message: "已收藏 · iCloud 同步失败：\(syncError.displayText)"))
            } else {
                presentToast(menu.toast(.heart, variant: .fill, message: "收藏成功"))
            }
        } catch {
            // 显示失败提示
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            presentToast(menu.toast(.circleAlert, message: "收藏失败：\(errorMessage)"))
            Logger.warning("收藏失败: \(error)", category: .favorite)
        }
    }

    @MainActor
    private func removeFavorite() async {
        do {
            try await favoriteModel.removeFavoriteRoom(room: room)

            if favoriteModel.favoriteICloudSyncEnabled, let syncError = favoriteModel.lastSyncError {
                presentToast(menu.toast(.cloud, message: "已取消收藏 · iCloud 同步失败：\(syncError.displayText)"))
            } else {
                presentToast(menu.toast(.heart, message: "已取消收藏"))
            }
        } catch {
            // 显示失败提示
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            presentToast(menu.toast(.circleAlert, message: "取消收藏失败：\(errorMessage)"))
            Logger.warning("取消收藏失败: \(error)", category: .favorite)
        }
    }
}

/// 直播间卡片按钮样式 - 提供按压缩放效果
struct LiveRoomCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.3), value: configuration.isPressed)
    }
}
