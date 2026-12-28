//
//  FavoriteView.swift
//  AngelLive
//
//  收藏列表 - 使用 UICollectionView 实现
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import UIKit

struct FavoriteView: View {
    @Environment(AppFavoriteModel.self) private var viewModel
    @Environment(\.displayScale) private var displayScale
    let embeddedInNavigationStack: Bool
    @State private var page = FavoritePageState()
    @State private var searchText = ""
    @State private var showsCloudSyncDetails = false
    /// 共享导航状态 - 在 PiP 背景/前台切换时保持稳定
    @State private var navigationState = LiveRoomNavigationState()
    /// 共享命名空间 - 用于 zoom 过渡动画
    @Namespace private var roomTransitionNamespace

    init(embeddedInNavigationStack: Bool = false) {
        self.embeddedInNavigationStack = embeddedInNavigationStack
    }

    var body: some View {
        playerPresentation
            .searchable(text: $searchText, prompt: page.segment == .onDemand ? "搜索片名或剧名" : "搜索主播名或房间标题")
            .favoritePageUpdates(page, favorites: viewModel)
            .task {
                await loadIfNeeded()
            }
    }

    @ViewBuilder
    private var playerPresentation: some View {
        Group {
            if embeddedInNavigationStack {
                favoriteList
            } else {
                NavigationStack {
                    favoriteList
                        .tabBarVisibilityRoot()
                }
            }
        }
        .roomPlayerZoomCover(navigationState, namespace: roomTransitionNamespace) { route in
            playerDestination(route)
        }
    }

    /// 收藏列表主体(UIKit 集合视图包装 + 安全区域/大标题处理),iOS 17/18/26 共用。
    private func favoriteContent(pageMargin: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let title = viewModel.onDemandFavoriteTitle {
                VStack(spacing: FavoritePosterHeaderMetrics.segmentSpacing) {
                    FavoriteCategorySwitcher(page: page, onDemandTitle: title)
                        .frame(height: MainCategoryStyle.height)
                    if page.segment == .onDemand {
                        FavoriteOnDemandControls(page: page, favorites: viewModel)
                            .padding(.horizontal, pageMargin)
                    }
                }
                // 大标题下方已预留原生页边距，扣除分栏文字上方的半行留白。
                .padding(.top, -(MainCategoryStyle.height - CategoryBarMetrics.titleSize) / 2)
                .padding(.bottom, page.segment == .onDemand ? 0 : FavoritePosterHeaderMetrics.liveHeaderInset)
            }
            FavoriteListViewControllerWrapper(
                page: page,
                searchText: searchText,
                navigationState: navigationState,
                namespace: roomTransitionNamespace
            )
            .id(page.segment)
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0) }
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 0) }
            .ignoresSafeArea(.container, edges: viewModel.shouldShowFavoriteCategorySwitch ? .bottom : [.top, .bottom])
        }
    }

    private var favoriteList: some View {
        GeometryReader { geometry in
            favoriteContent(pageMargin: PosterGridMetrics.pageMargin(for: geometry.size.width))
        }
        // 严格保留原生大标题结构与折叠行为，不加自定义副标题与横幅。
        .navigationTitle("收藏")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if viewModel.cloudReturnError, !viewModel.roomList.isEmpty {
                    Button {
                        showsCloudSyncDetails = true
                    } label: {
                        KubaiMenuTemplateImages.shared.image(.cloudLightning, size: 19, strokeWidth: 2.0,
                                                                   displayScale: displayScale)
                    }
                    .accessibilityLabel("云同步暂不可用")
                    .accessibilityHint("本地收藏仍可使用，查看同步说明")
                }
                if page.segment == .live {
                    FavoriteRefreshToolbarButton(viewModel: viewModel)
                } else {
                    Button {
                        Task { await page.refresh(viewModel) }
                    } label: {
                        KubaiMenuTemplateImages.shared.image(.rotateCw, displayScale: displayScale)
                    }
                    .disabled(viewModel.isCloudSyncing || viewModel.isLoading)
                    .accessibilityLabel("同步收藏并刷新观看进度")
                    .accessibilityIdentifier("favorite.toolbar.refresh")
                }
                LiveRoomDensityToolbarMenu()
            }
        }
        .sheet(isPresented: $showsCloudSyncDetails) {
            NavigationStack {
                FavoriteCloudUnavailableView(
                    statusMessage: viewModel.cloudKitStateString,
                    syncError: viewModel.lastSyncError,
                    hasLocalFavorites: !viewModel.roomList.isEmpty,
                    isRefreshing: viewModel.isCloudSyncing,
                    onRetry: {
                        Task { await page.refresh(viewModel) }
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsCloudSyncDetails = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: viewModel.cloudKitReady) { _, isReady in
            if isReady { showsCloudSyncDetails = false }
        }
        .roomPlayerPushDestination(navigationState) { route in
            playerDestination(route)
        }
    }

    @ViewBuilder
    private func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route, entryRoomSource: .favorite)
            .roomEntryTransition(route.animation)
            .tabBarHidden()
    }

    @MainActor
    private func loadIfNeeded() async {
        if page.segment == .live, viewModel.shouldSync(reason: .pageAppear) {
            await viewModel.syncWithActor(reason: .pageAppear)
        }
    }
}

/// 收藏页导航栏原生刷新按钮：与密度菜单同属 topBarTrailing 组，iOS 26 自动融合进同一 Liquid Glass 胶囊。
/// 平衡档且数据陈旧（≥ 5 分钟）时仅在图标右上角点亮 6pt 主强调色微点，点击立即手动刷新。
private struct FavoriteRefreshToolbarButton: View {
    let viewModel: AppFavoriteModel
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let showsStaleDot = viewModel.shouldShowStaleRefreshIndicator(at: context.date)
            Button {
                Task { await viewModel.pullToRefresh() }
            } label: {
                ZStack(alignment: .topTrailing) {
                    KubaiMenuTemplateImages.shared.image(.rotateCw, displayScale: displayScale)
                    if showsStaleDot {
                        Circle()
                            .fill(AppConstants.Colors.accent)
                            .frame(width: 6, height: 6)
                            .offset(x: 2, y: -2)
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(viewModel.isFavoriteStatusRefreshing || viewModel.isLoading)
            .accessibilityLabel("刷新收藏")
            .accessibilityValue(
                viewModel.isFavoriteStatusRefreshing
                    ? "正在刷新"
                    : (showsStaleDot ? "数据已超过 5 分钟，轻点刷新" : (viewModel.relativeLastRefreshText(at: context.date) ?? ""))
            )
            .accessibilityIdentifier("favorite.toolbar.refresh")
        }
    }
}

/// 在收藏页展示登录指引，不改动共享同步状态。
struct FavoriteCloudUnavailableView: View {
    let statusMessage: String
    let syncError: SyncError?
    let hasLocalFavorites: Bool
    let isRefreshing: Bool
    let onRetry: () -> Void
    @State private var showsSignInInstructions = false

    private var needsSignIn: Bool {
        // The legacy account-status path still supplies a string rather than SyncError.
        syncError?.kind == .notSignedIn || statusMessage.hasPrefix("未登录")
    }

    private var explanation: String {
        if needsSignIn {
            return "尚未登录 iCloud，暂时无法同步其他设备上的收藏。"
        }
        return statusMessage.replacingOccurrences(
            of: "系统设置-用户和账户",
            with: "系统「设置」顶部的 Apple 账户"
        )
    }

    var body: some View {
        let localStatus = hasLocalFavorites
            ? String(localized: "这台设备上的收藏仍可正常浏览和使用。")
            : String(localized: "这台设备还没有收藏。你仍可以浏览直播并添加收藏，内容会保存在本地。")
        AppEmptyStateView(
            icon: needsSignIn ? .userCheck : .triangleAlert, tone: needsSignIn ? .accent : .warning, surface: .page,
            title: String(localized: "云同步暂不可用"), message: explanation
        ) {
            Text(localStatus)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
            Button {
                if needsSignIn { showsSignInInstructions = true } else { onRetry() }
            } label: {
                Text(needsSignIn ? "查看登录方法" : "重新检查同步")
                    .frame(minWidth: 128, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(AppConstants.Colors.accent)
            .disabled(!needsSignIn && isRefreshing)
            if needsSignIn {
                Button("已登录，重新检查", action: onRetry)
                    .frame(minHeight: 44)
                    .disabled(isRefreshing)
            }
        }
        .background(AppConstants.Colors.primaryBackground)
        .alert("登录 iCloud", isPresented: $showsSignInInstructions) {
            Button("知道了", role: .cancel) { }
        } message: {
            Text("1. 打开这台设备的系统「设置」。\n2. 点击顶部的 Apple 账户入口，按提示登录。\n3. 返回 AngelLive，点击「已登录，重新检查」。\n\n如果已经登录，请在「设置」→ Apple 账户 → iCloud 中检查 AngelLive 的使用权限。")
        }
    }
}

#Preview {
    FavoriteView()
        .environment(AppFavoriteModel())
}
