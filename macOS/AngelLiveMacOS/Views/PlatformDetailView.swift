//
//  PlatformDetailView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

import SharedAssets
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import Kingfisher
import Pow

struct PlatformDetailView: View {
    @Environment(PlatformDetailViewModel.self) private var viewModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.openWindow) private var openWindow
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.displayScale) private var displayScale
    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @State private var showCategorySheet = false
    @State private var isRefreshing = false
    @State private var showCapabilityPopover = false
    @State private var showPlatformSearch = false
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 根据平台类型生成登录相关的错误标题
    private var authErrorTitle: String {
        let platformName = LiveParseTools.getLivePlatformName(viewModel.platform.liveType)
        return "加载失败-请登录\(platformName)账号"
    }

    /// 当前分类图标 URL（如果有）
    private var categoryIconURL: URL? {
        guard let icon = viewModel.currentSubCategory?.icon, !icon.isEmpty else { return nil }
        return URL(string: icon)
    }

    /// 平台默认图标
    private var platformIcon: NSImage? {
        MacPlatformIconProvider.tabImage(
            for: viewModel.platform.liveType,
            catalogRevision: usesFullUI ? pluginAvailability.catalogRevision : nil,
            pixelSize: max(1, Int(ceil(16 * displayScale)))
        )
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        VStack(spacing: 0) {
            if let error = viewModel.categoryError {
                ErrorView(
                    title: error.isAuthRequired ? authErrorTitle : "加载失败",
                    message: error.liveParseMessage,
                    detailMessage: error.liveParseDetail,
                    curlCommand: error.liveParseCurl,
                    showRetry: true,
                    showLoginButton: error.showsLoginAction,
                    onRetry: {
                        Task {
                            await viewModel.loadCategories()
                        }
                    },
                    onLogin: error.showsLoginAction ? {
                        authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                            pluginIDs: SandboxPluginCatalog.platform(for: viewModel.platform.liveType)
                                .map { [$0.pluginId] } ?? []
                        )
                    } : nil
                )
            } else if viewModel.isLoadingCategories && viewModel.categories.isEmpty {
                ProgressView("加载分类中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !viewModel.categories.isEmpty {
                // 房间列表
                roomListView
            } else {
                ErrorView.empty(
                    title: "暂无分类",
                    message: "当前页面还没有可用分类，请稍后再试。",
                    symbolName: "list.bullet.rectangle",
                    tint: .secondary
                )
            }
        }
        .navigationTitle(viewModel.platform.title)
        .toolbar() {
            ToolbarItemGroup() {
                Button {
                    showCategorySheet.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Group {
                            if let iconURL = categoryIconURL {
                                KFImage.categoryIcon(iconURL, usesFullUI: usesFullUI, displayScale: displayScale)
                                    .placeholder {
                                        if let platformIcon {
                                            Image(nsImage: platformIcon)
                                                .resizable()
                                                .scaledToFit()
                                        } else {
                                            Image(systemName: "puzzlepiece.extension")
                                                .resizable()
                                                .scaledToFit()
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .resizable()
                                    .scaledToFit()
                            } else if let platformIcon {
                                Image(nsImage: platformIcon)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                Image(systemName: "puzzlepiece.extension")
                                    .resizable()
                                    .scaledToFit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 16, height: 16)
                        .background(Color.gray.opacity(0.2))
                        .clipShape(Circle())
                        
                        Text(viewModel.currentCategoryTitle)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption)
                    }
                    .padding(.vertical, 8)
                }
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }
            
            ToolbarItemGroup() {
                if usesFullUI {
                    MacLiveRoomDensityMenu()
                }

                Button {
                    showCapabilityPopover.toggle()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.body)
                        .frame(width: 16, height: 16)
                }
                .popover(isPresented: $showCapabilityPopover) {
                    PlatformCapabilityPopover(liveType: viewModel.platform.liveType)
                }
                .buttonStyle(.plain)
                .frame(width: 36, height: 36)

                Button {
                    refreshContent()
                } label: {
                    Image(systemName: "arrow.trianglehead.2.counterclockwise")
                        .font(.body)
                        .frame(width: 16, height: 16)
                }
                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                .animation(
                    isRefreshing ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                    value: isRefreshing
                )
                .disabled(isRefreshing || viewModel.isLoadingRooms)
                .buttonStyle(.plain)
                .frame(width: 36, height: 36)

                if !RoomSearchKind.platformOptions(for: viewModel.platform.liveType).isEmpty {
                    Button {
                        showPlatformSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.body)
                            .frame(width: 16, height: 16)
                    }
                    .accessibilityLabel("搜索当前平台")
                    .help("搜索当前平台")
                    .buttonStyle(.plain)
                    .frame(width: 36, height: 36)
                }
            }
        }
        .sheet(isPresented: $showPlatformSearch) {
            MacPlatformSearchView(platform: viewModel.platform)
        }
        .sheet(isPresented: $showCategorySheet) {
            CategoryManagementView { showCategorySheet = false }
                .environment(viewModel)
                .macSettingsSheetPresentation()
                .frame(minWidth: 620, idealWidth: 680, minHeight: 460, idealHeight: 520)
        }
        .task {
            if viewModel.categories.isEmpty {
                await viewModel.loadCategories()
            }
        }
        .sheet(item: $authenticationRecoveryRequest) { request in
            NavigationStack {
                MacAccountManagementView(recoveryPluginIDs: request.pluginIDs)
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 600, minHeight: 480)
        }
    }

    // MARK: - 一级分类导航
    private var mainCategoryNavigator: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(Array(viewModel.categories.enumerated()), id: \.offset) { index, category in
                        Button(action: {
                            Task {
                                await viewModel.selectMainCategory(index: index)
                            }
                        }) {
                            Text(category.title)
                                .font(viewModel.selectedMainCategoryIndex == index ? .headline : .subheadline)
                                .fontWeight(viewModel.selectedMainCategoryIndex == index ? .bold : .regular)
                                .foregroundColor(viewModel.selectedMainCategoryIndex == index ? .white : .primary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(viewModel.selectedMainCategoryIndex == index ? Color.accentColor : Color.gray.opacity(0.2))
                                )
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: viewModel.selectedMainCategoryIndex) { _, newValue in
                withAnimation {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .frame(height: 50)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - 二级分类导航
    private var subCategoryNavigator: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(Array(viewModel.currentSubCategories.enumerated()), id: \.offset) { index, subCategory in
                        Button(action: {
                            Task {
                                await viewModel.selectSubCategory(index: index)
                            }
                        }) {
                            Text(subCategory.title)
                                .foregroundColor(viewModel.selectedSubCategoryIndex == index ? .accentColor : .secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: viewModel.selectedSubCategoryIndex) { _, newValue in
                withAnimation {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
        .frame(height: 40)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    // MARK: - 房间列表视图
    @ViewBuilder
    private var roomListView: some View {
        let rooms = viewModel.roomList
        let density = usesFullUI ? PlatformAppearanceStore.shared.liveRoomDensity(for: .mac) : .standard
        let cardWidths = density.macLiveRoomCardWidths
        let gridSpacing: CGFloat = 16

        switch viewModel.roomListPhase {
        case .skeleton:
            LiveRoomSkeletonGrid(
                minCardWidth: cardWidths.lowerBound,
                maxCardWidth: cardWidths.upperBound,
                horizontalSpacing: gridSpacing,
                verticalSpacing: gridSpacing,
                horizontalPadding: gridSpacing,
                viewportVerticalPadding: gridSpacing
            )
            .shimmering(active: !reduceMotion)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
        case .failure:
            if let error = viewModel.roomError {
                ErrorView(
                    title: error.isAuthRequired ? authErrorTitle : "加载失败",
                    message: error.liveParseMessage,
                    detailMessage: error.liveParseDetail,
                    curlCommand: error.liveParseCurl,
                    showRetry: true,
                    showLoginButton: error.showsLoginAction,
                    isRetrying: viewModel.isLoadingRooms,
                    onRetry: {
                        Task {
                            await viewModel.loadRoomList()
                        }
                    },
                    onLogin: error.showsLoginAction ? {
                        authenticationRecoveryRequest = AuthenticationRecoveryRequest(
                            pluginIDs: SandboxPluginCatalog.platform(for: viewModel.platform.liveType)
                                .map { [$0.pluginId] } ?? []
                        )
                    } : nil
                )
            }
        case .empty:
            ErrorView.empty(
                title: "暂无直播",
                message: "换个分类看看，或稍后再试",
                symbolName: "video.slash",
                tint: .secondary,
                isRetrying: viewModel.isLoadingRooms,
                onRetry: {
                    Task { await viewModel.loadRoomList() }
                }
            )
        case .content:
            ScrollView {
                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(minimum: cardWidths.lowerBound, maximum: cardWidths.upperBound),
                            spacing: gridSpacing
                        )
                    ],
                    spacing: gridSpacing
                ) {
                    ForEach(rooms) { room in
                        Button {
                            fullscreenPlayerManager.openRoom(
                                room,
                                openWindow: openWindow,
                                usesFullUI: usesFullUI,
                                categoryRooms: viewModel.currentRoomListModel
                            )
                        } label: {
                            LiveRoomCard(room: room, maximumCardWidth: cardWidths.upperBound)
                        }
                        .buttonStyle(MacRoomCardButtonStyle())
                        .macRoomCardHoverEffect()
                        .onAppear {
                            // 分页加载
                            if room.roomId == rooms.last?.roomId {
                                Task {
                                    await viewModel.loadMore()
                                }
                            }
                        }
                    }
                }
                .padding(gridSpacing)

                if viewModel.isLoadingMoreRooms {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, gridSpacing)
                } else if !viewModel.hasMoreRooms && !rooms.isEmpty {
                    Text("已经到底了")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, gridSpacing)
                }
            }
            .refreshable {
                await viewModel.loadRoomList()
            }
        }
    }

    // MARK: - Helper Functions
    private func refreshContent() {
        guard !isRefreshing else { return }

        Task {
            isRefreshing = true
            await viewModel.refreshAll()
            isRefreshing = false
        }
    }

}

// MARK: - 直播间卡片尺寸

extension PlatformGridDensity {
    var macLiveRoomCardWidths: ClosedRange<CGFloat> {
        switch self {
        case .comfortable: 260...360
        case .standard: 180...260
        case .compact: 146...196
        }
    }
}

struct MacLiveRoomDensityMenu: View {
    private var densityBinding: Binding<PlatformGridDensity> {
        Binding(
            get: { PlatformAppearanceStore.shared.liveRoomDensity(for: .mac) },
            set: { PlatformAppearanceStore.shared.updateLiveRoomDensity($0, for: .mac) }
        )
    }

    var body: some View {
        Menu {
            Picker("卡片尺寸", selection: densityBinding) {
                Label("舒展", systemImage: "rectangle.grid.1x2").tag(PlatformGridDensity.comfortable)
                Label("标准", systemImage: "square.grid.2x2").tag(PlatformGridDensity.standard)
                Label("紧凑", systemImage: "square.grid.3x2").tag(PlatformGridDensity.compact)
            }
        } label: {
            Label("卡片尺寸", systemImage: "square.grid.2x2")
        }
        .help("卡片尺寸")
        .accessibilityLabel("卡片尺寸")
        .accessibilityIdentifier("liveroom.density.menu")
    }
}

// MARK: - 直播间卡片
struct LiveRoomCard: View {
    let room: LiveModel
    let showsCoverBadge: Bool
    private let maximumCardWidth: CGFloat
    private let isFavoritedOverride: Bool?
    private let onRemoveFromHistory: (@MainActor () -> Void)?
    private let subtitle: String?
    private let allowsFavoriteActions: Bool

    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(ToastManager.self) private var toastManager
    @Environment(\.displayScale) private var displayScale
    @State private var isFavoriteLoading = false
    @State private var isFavoriteAnimating = false

    init(
        room: LiveModel,
        maximumCardWidth: CGFloat = PlatformGridDensity.standard.macLiveRoomCardWidths.upperBound,
        showsCoverBadge: Bool = false,
        isFavoritedOverride: Bool? = nil,
        onRemoveFromHistory: (@MainActor () -> Void)? = nil,
        subtitle: String? = nil,
        allowsFavoriteActions: Bool = true
    ) {
        self.room = room
        self.maximumCardWidth = maximumCardWidth
        self.showsCoverBadge = showsCoverBadge
        self.isFavoritedOverride = isFavoritedOverride
        self.onRemoveFromHistory = onRemoveFromHistory
        self.subtitle = subtitle
        self.allowsFavoriteActions = allowsFavoriteActions
    }

    private var isFavorited: Bool {
        if let isFavoritedOverride { return isFavoritedOverride }
        if usesFullUI {
            return favoriteModel.isFavorited(room: room)
        }
        return favoriteModel.roomList.contains { $0.roomId == room.roomId }
    }

    // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//    private var badgeLiveState: LiveState {
//        guard let liveState = room.liveState, let state = LiveState(rawValue: liveState) else {
//            return .live
//        }
//        return state
//    }

    private var coverURL: URL? {
        guard !room.roomCover.isEmpty, let url = URL(string: room.roomCover) else { return nil }
        return url
    }

    private func cardImage(_ url: URL) -> KFImage {
        let image = KFImage(url)
        guard usesFullUI else { return image }
        return image
            .loadDiskFileSynchronously(false)
            .backgroundDecode()
            .cancelOnDisappear(true)
    }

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
        VStack(alignment: .leading, spacing: 8) {
            coverView
                // TODO: 平台图标和直播状态暂时隐藏，待重新设计后恢复
//                .overlay(alignment: .topTrailing) {
//                    if showsCoverBadge {
//                        coverInfoBadge
//                            .padding(6)
//                    }
//                }
                .clipShape(RoundedRectangle(cornerRadius: AppConstants.CornerRadius.lg))

            HStack(spacing: 8) {
                if isPlaylistRoom {
                    ZStack {
                        Circle().fill(Color(nsColor: .quaternarySystemFill))
                        if let url = URL(string: room.userHeadImg), !room.userHeadImg.isEmpty {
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
                RemoteAvatarView(url: URL(string: room.userHeadImg), size: 32) {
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
                        if usesFullUI {
                            TranslatedRoomTitle(room.roomTitle.orDash)
                        } else {
                            Text(room.roomTitle.orDash)
                        }
                    }
                        .font(.subheadline.bold())
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    Text(subtitle ?? room.userName.orDash)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()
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
            if allowsFavoriteActions && !saved {
                Button {
                    Task { await addFavorite() }
                } label: {
                    if usesFullUI {
                        Label("收藏", kubaiMenuIcon: .heart, variant: .fill, displayScale: displayScale)
                    } else {
                        Label("收藏", systemImage: "heart.fill")
                    }
                }
            }
            if usesFullUI, room.liveType != .placeholder {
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
                    if usesFullUI {
                        Label("取消收藏", kubaiMenuIcon: .heart, displayScale: displayScale)
                    } else {
                        Label("取消收藏", systemImage: "heart.slash.fill")
                    }
                }
            }
            if let callback = onRemoveFromHistory {
                Divider()
                Button(role: .destructive, action: callback) {
                    if usesFullUI {
                        Label("删除历史记录", kubaiMenuIcon: .trash, displayScale: displayScale)
                    } else {
                        Label("删除历史记录", systemImage: "trash")
                    }
                }
                .accessibilityIdentifier("history.remove")
            }
        }
    }

    /// 播放列表（IPTV）频道没有直播截图：台标按比例完整显示在中性底色上，无台标时显示首字。
    private var isPlaylistRoom: Bool {
        PlaylistPlatformIdentity.isPlaylist(room.liveType)
    }

    private var logoCoverView: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle()
                    .fill(Color(nsColor: .quaternarySystemFill))
                if let coverURL {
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

    private func logoMonogram(size: CGFloat) -> some View {
        Text(PlaylistIconCache.monogram(for: room.roomTitle))
            .font(.system(size: max(size, 12), weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var coverView: some View {
        if isPlaylistRoom {
            logoCoverView
        } else {
            standardCoverView
        }
    }

    private var standardCoverView: some View {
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

    private var coverDownsampleSize: CGSize {
        let headroom: CGFloat = 1.25
        return CGSize(
            width: maximumCardWidth * headroom,
            height: maximumCardWidth / CGFloat(AppConstants.AspectRatio.pic) * headroom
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
//        .background(
//            Capsule(style: .continuous)
//                .fill(Color.black.opacity(0.58))
//        )
//        .overlay(
//            Capsule(style: .continuous)
//                .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
//        )
//        .shadow(color: .black.opacity(0.14), radius: 6, x: 0, y: 2)
//    }
//
//    @ViewBuilder
//    private var platformBadgeIcon: some View {
//        if let image = MacPlatformIconProvider.tabImage(for: room.liveType) {
//            Image(nsImage: image)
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

    private func showFavoriteToast(_ icon: KubaiLineName, shellIcon: String, message: String, type: ToastMessage.ToastType) {
        if usesFullUI {
            toastManager.show(kubaiIcon: icon, message: message, type: type)
        } else {
            toastManager.show(icon: shellIcon, message: message, type: type)
        }
    }

    @MainActor
    private func addFavorite() async {
        guard !isFavoriteLoading else { return }
        isFavoriteLoading = true
        defer { isFavoriteLoading = false }

        do {
            try await favoriteModel.addFavorite(room: room)
            isFavoriteAnimating.toggle()
            showFavoriteToast(.heart, shellIcon: "heart.fill", message: "收藏成功", type: .success)
        } catch {
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            showFavoriteToast(.circleAlert, shellIcon: "xmark.circle.fill", message: "收藏失败：\(errorMessage)", type: .error)
            Logger.warning("收藏失败: \(error)", category: .favorite)
        }
    }

    @MainActor
    private func removeFavorite() async {
        guard !isFavoriteLoading else { return }
        isFavoriteLoading = true
        defer { isFavoriteLoading = false }

        do {
            try await favoriteModel.removeFavoriteRoom(room: room)
            isFavoriteAnimating.toggle()
            showFavoriteToast(.heart, shellIcon: "heart.slash.fill", message: "已取消收藏", type: .info)
        } catch {
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            showFavoriteToast(.circleAlert, shellIcon: "xmark.circle.fill", message: "取消收藏失败：\(errorMessage)", type: .error)
            Logger.warning("取消收藏失败: \(error)", category: .favorite)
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
