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

    @Environment(\.colorScheme) private var colorScheme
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
        RoundedRectangle(cornerRadius: AppConstants.CornerRadius.md, style: .continuous)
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
        let content = Group {
            if let channel = room.playlistChannel {
                let resolvedWidth = referenceWidth ?? width ?? 200
                PlaylistChannelContent(channel: channel, logo: room.roomCover, width: resolvedWidth) { guide, artwork in
                    PlaylistRoomCard(name: room.roomTitle, group: room.userName, guide: guide, artwork: artwork,
                                     compact: resolvedWidth < 136,
                                     badge: PlaylistCardGuide.badge(quality: room.badgeText, offline: room.liveState == LiveState.close.rawValue),
                                     transitionID: resolvedTransitionSourceID, namespace: namespace)
                }
                .id(channel)
            } else {
                VStack(alignment: .leading, spacing: LiveRoomCardMetrics.infoSpacing) {
                    cardCover
                    roomInfo
                }
            }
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
                    .clipShape(cardShape)
            } else {
                coverView
                    .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
                    .clipShape(cardShape)
            }
        }
        .overlay {
            cardShape.strokeBorder(colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.06), lineWidth: 0.5)
                .allowsHitTesting(false)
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
        let text = LiveRoomCardText(
            title: room.roomTitle.orDash, host: room.userName, subtitle: displaySubtitle,
            isLive: !usesLogoCover && (room.liveState == nil || room.liveState == LiveState.live.rawValue),
            sourceName: SandboxPluginCatalog.platform(for: room.liveType)?.platformName
        )
        return HStack(alignment: .top, spacing: 8) {
            if !isCompactLayout {
                avatarView
                    .frame(width: LiveRoomCardMetrics.avatarSize, height: LiveRoomCardMetrics.avatarSize)
                    .clipShape(Circle())
                    .overlay {
                        Circle().strokeBorder(colorScheme == .dark ? .white.opacity(0.12) : .black.opacity(0.06),
                                              lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
            }

            VStack(alignment: .leading, spacing: LiveRoomCardMetrics.metadataSpacing) {
                Group {
                    if room.isDirectStreamRoom || text.title != room.roomTitle.orDash {
                        Text(verbatim: text.title)
                    } else {
                        TranslatedRoomTitle(text.title)
                    }
                }
                .font(presentation.titleFont(compact: isCompactLayout, dynamicTypeSize: dynamicTypeSize))
                .foregroundStyle(AppConstants.Colors.primaryText)
                .lineLimit(presentation == .home ? 2 : 1)
                .fixedSize(horizontal: false, vertical: presentation == .home)

                Text(verbatim: text.subtitle.isEmpty ? " " : text.subtitle)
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
                    LiveRoomImage(url: url, liveType: room.liveType, processor: DownsamplingImageProcessor(
                        size: CGSize(width: geometry.size.width, height: geometry.size.height)
                    ), mode: .fit) {
                        logoMonogram(size: geometry.size.height * 0.4)
                    }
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

    /// 直播封面只显示处理好的单张位图，台标保留原始比例。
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
            if let url = coverURL, geometry.size.width > 0 {
                LiveRoomImage(url: url, liveType: room.liveType, processor: LiveRoomCoverProcessor(
                    width: geometry.size.width, scale: displayScale
                ), mode: .fill) {
                    placeholderCover()
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                placeholderCover()
            }
        }
    }

    /// 头像：无效 URL 时展示占位；播放列表频道显示台标。
    private var avatarView: some View {
        Group {
            if usesLogoCover {
                ZStack {
                    Circle().fill(AppConstants.Colors.secondaryBackground)
                    if let url = avatarURL {
                        LiveRoomImage(url: url, liveType: room.liveType, processor: avatarProcessor, mode: .fit) {
                            logoMonogram(size: 13)
                        }
                        .padding(5)
                    } else {
                        logoMonogram(size: 13)
                    }
                }
            } else if let url = avatarURL {
                LiveRoomImage(url: url, liveType: room.liveType, processor: avatarProcessor, mode: .fill) {
                    avatarPlaceholder
                }
            } else {
                avatarPlaceholder
            }
        }
    }

    private var avatarProcessor: DownsamplingImageProcessor {
        DownsamplingImageProcessor(size: CGSize(width: 48, height: 48))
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

/// 直播间卡片按钮样式 - 提供按压缩放效果
struct LiveRoomCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.3), value: configuration.isPressed)
    }
}
