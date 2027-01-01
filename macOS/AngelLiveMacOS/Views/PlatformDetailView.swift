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
    let isSelected: Bool
    @Environment(PlatformDetailViewModel.self) private var viewModel

    init(isSelected: Bool = true) {
        self.isSelected = isSelected
    }
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.openWindow) private var openWindow
    @Environment(\.displayScale) private var displayScale
    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @State private var showCategorySheet = false
    @State private var showCapabilityPopover = false
    @State private var showPlatformSearch = false
    @State private var authenticationRecoveryRequest: AuthenticationRecoveryRequest?
    @State private var directStreamsRevision: UInt = 0
    @State private var editingBookmark: StreamBookmark?
    @State private var removingBookmark: StreamBookmark?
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
            catalogRevision: pluginAvailability.catalogRevision,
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
                if profile.kind.usesPosterPresentation {
                    posterLoading
                } else {
                    ProgressView("加载分类中...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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
                                KFImage.categoryIcon(
                                    iconURL,
                                    displayScale: displayScale,
                                    liveType: viewModel.platform.liveType
                                )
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
                MacLiveRoomDensityMenu()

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
                .accessibilityLabel("查看支持的功能")
                .buttonStyle(.plain)
                .frame(width: 36, height: 36)

                Button {
                    refreshContent()
                } label: {
                    Image(systemName: "arrow.trianglehead.2.counterclockwise")
                        .font(.body)
                        .frame(width: 16, height: 16)
                }
                .rotationEffect(.degrees(viewModel.isManualRefreshing && !reduceMotion ? 360 : 0))
                .animation(
                    viewModel.isManualRefreshing && !reduceMotion
                        ? .linear(duration: 1).repeatForever(autoreverses: false)
                        : .default,
                    value: viewModel.isManualRefreshing
                )
                .disabled(viewModel.isManualRefreshing || viewModel.isLoadingRooms)
                .accessibilityLabel("刷新当前分类")
                .help("刷新当前分类 (⌘R)，右键可重新加载全部分类目录")
                .buttonStyle(.plain)
                .frame(width: 36, height: 36)
                .contextMenu {
                    Button("刷新当前分类") {
                        refreshContent()
                    }
                    Button("重新加载全部分类目录") {
                        refreshCategoriesAndRooms()
                    }
                }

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
        .onReceive(NotificationCenter.default.publisher(for: .directStreamsDidChange)) { _ in
            if DirectStreamPlatformIdentity.isDirectStream(viewModel.platform.liveType) {
                directStreamsRevision &+= 1
            }
        }
        .task(id: directStreamsRevision) {
            if viewModel.categories.isEmpty {
                await viewModel.loadCategories()
            } else if DirectStreamPlatformIdentity.isDirectStream(viewModel.platform.liveType) {
                await viewModel.loadRoomList()
            }
        }
        .sheet(item: $editingBookmark) { bookmark in
            MacEditBookmarkSheet(bookmark: bookmark)
        }
        .confirmationDialog("删除直链？", isPresented: Binding(
            get: { removingBookmark != nil }, set: { if !$0 { removingBookmark = nil } }
        ), titleVisibility: .visible, presenting: removingBookmark) { bookmark in
            Button("删除“\(bookmark.title)”", role: .destructive) {
                Task {
                    guard let latest = StreamBookmarkService.shared.bookmark(id: bookmark.id) else { return }
                    await StreamBookmarkService.shared.remove(latest)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("删除后，关联的收藏和观看历史可能无法播放。")
        }
        .sheet(item: $authenticationRecoveryRequest) { request in
            NavigationStack {
                MacAccountManagementView(recoveryPluginIDs: request.pluginIDs)
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 600, minHeight: 480)
        }
        .modifier(
            MacPageRefreshRegistration(
                isSelected: isSelected,
                action: MacPageRefreshAction(id: ObjectIdentifier(viewModel)) {
                    refreshContent()
                }
            )
        )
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
    private var profile: OnDemandListProfile {
        .profile(for: PlatformHostBehavior.presentationKind(for: viewModel.platform.liveType))
    }

    private var posterLoading: some View {
        ScrollView {
            MacPosterGrid {
                ForEach(0..<24, id: \.self) { _ in MacPosterSkeleton() }
            }
            .shimmering(active: !reduceMotion)
        }
        .scrollDisabled(true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载")
    }

    @ViewBuilder
    private var roomListView: some View {
        let rooms = viewModel.roomList
        let density = PlatformAppearanceStore.shared.liveRoomDensity(for: .mac)
        let cardWidths = density.macLiveRoomCardWidths
        let gridSpacing: CGFloat = 16

        switch viewModel.roomListPhase {
        case .skeleton where profile.kind.usesPosterPresentation:
            posterLoading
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
                title: profile.emptyTitle,
                message: profile.emptyMessage,
                symbolName: profile.kind.isOnDemand ? profile.emptySymbolName : "video.slash",
                tint: .secondary,
                layout: .compact(minHeight: 0),
                isRetrying: viewModel.isLoadingRooms,
                onRetry: {
                    Task { await viewModel.loadRoomList() }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .content:
            ScrollView {
                let usesPosters = profile.kind.usesPosterPresentation
                let items = Group {
                    ForEach(rooms) { room in
                        Button {
                            fullscreenPlayerManager.openRoom(
                                room,
                                openWindow: openWindow,
                                categoryRooms: viewModel.currentRoomListModel
                            )
                        } label: {
                            if usesPosters {
                                MacPosterCard(room: room)
                            } else {
                                LiveRoomCard(
                                    room: room, maximumCardWidth: cardWidths.upperBound,
                                    onEditBookmark: { editingBookmark = $0 },
                                    onDeleteBookmark: { removingBookmark = $0 }
                                )
                            }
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
                if usesPosters {
                    MacPosterGrid { items }
                } else {
                    LazyVGrid(columns: [
                        GridItem(.adaptive(minimum: cardWidths.lowerBound, maximum: cardWidths.upperBound),
                                 spacing: gridSpacing)
                    ], spacing: gridSpacing) { items }
                    .padding(gridSpacing)
                }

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
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                await viewModel.refreshCurrentCategory()
            }
        }
    }

    // MARK: - Helper Functions
    private func refreshContent() {
        viewModel.triggerCurrentCategoryRefresh()
    }

    private func refreshCategoriesAndRooms() {
        viewModel.triggerCategoriesAndRoomsRefresh()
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
