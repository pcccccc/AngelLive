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
    @Environment(\.tabBarSelectionContext) private var tab
    let embeddedInNavigationStack: Bool
    @State private var page = FavoritePageState(installedSourcesOnly: true)
    @State private var searchInput = FavoriteSearchInput()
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

    private var favoriteList: some View {
        let search = FavoriteSearchPresentation(inTabView: tab != nil, pushed: embeddedInNavigationStack)
        return FavoriteListViewControllerWrapper(
            page: page,
            searchText: searchInput.text,
            navigationState: navigationState,
            namespace: roomTransitionNamespace
        )
        .ignoresSafeArea(.container, edges: .vertical)
        .favoriteSearch(input: $searchInput, presentation: search,
                        prompt: page.segment == .onDemand ? "搜索片名或剧名" : "搜索主播名或房间标题")
        .favoriteNavigationBar()
        .navigationTitle("收藏")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if viewModel.cloudReturnError, !viewModel.roomList.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsCloudSyncDetails = true
                    } label: {
                        KubaiMenuTemplateImages.shared.image(.cloudLightning, size: 19, strokeWidth: 2.0,
                                                                   displayScale: displayScale)
                    }
                    .accessibilityLabel("云同步暂不可用")
                    .accessibilityHint("本地收藏仍可使用，查看同步说明")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if #available(iOS 26.0, *), search == .trailingGroupFilter {
                    let active = search.highlightsFilter(isPresented: searchInput.isEditing, text: searchInput.text)
                    Button {
                        searchInput.toggleEditing()
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(active ? Color.accentColor : .primary)
                    }
                    .accessibilityLabel("筛选收藏")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("favorite.toolbar.filter")
                }
                FavoriteRefreshToolbarButton(viewModel: viewModel, page: page)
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
                        Task { await page.refreshFromButton(viewModel) }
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

private extension View {
    @ViewBuilder
    func favoriteSearch(input: Binding<FavoriteSearchInput>, presentation: FavoriteSearchPresentation,
                        prompt: LocalizedStringKey) -> some View {
        let text = input.text
        if #available(iOS 26.0, *) {
            switch presentation {
            case .trailingGroupFilter:
                // 根页挂载 searchable 会让系统在移除搜索按钮后仍保留顶部抽屉。
                safeAreaInset(edge: .bottom, spacing: 0) {
                    FavoriteFilterBar(input: input, prompt: prompt)
                }
            case .bottomBarField:
                searchable(text: text, placement: .automatic, prompt: prompt)
                    .searchToolbarBehavior(.automatic)
                    .toolbar { DefaultToolbarItem(kind: .search, placement: .bottomBar) }
            }
        } else {
            searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        }
    }

    @ViewBuilder func favoriteNavigationBar() -> some View {
        if #available(iOS 27.0, *) {
            toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            self
        }
    }
}

@available(iOS 26.0, *)
private struct FavoriteFilterBar: View {
    @Binding var input: FavoriteSearchInput
    let prompt: LocalizedStringKey
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if input.isEditing {
                GlassEffectContainer(spacing: AppConstants.Spacing.sm) {
                    HStack(spacing: AppConstants.Spacing.sm) {
                        field
                        Button("取消") { input.cancel() }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            .fixedSize()
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("favorite.filter.cancel")
                    }
                }
                .containerRelativeFrame(.horizontal) { width, _ in
                    max(0, width - 2 * PosterGridMetrics.pageMargin(for: width))
                }
                .padding(.vertical, AppConstants.Spacing.sm)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: input.isEditing)
    }

    private var field: some View {
        HStack(spacing: AppConstants.Spacing.sm) {
            KubaiLineIcon(.search, progress: 0, size: 18, strokeWidth: 2.1,
                          variant: .outline, color: .secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $input.text)
                .focused($focused)
                .frame(minHeight: 44)
                .onAppear { focused = true }
                .onChange(of: focused) { _, focused in
                    if !focused { input.endEditing() }
                }
                .submitLabel(.done)
                .onSubmit { input.endEditing() }
                .accessibilityIdentifier("favorite.filter.field")
            if !input.text.isEmpty {
                Button {
                    input.text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel("清除筛选内容")
                .accessibilityIdentifier("favorite.filter.clear")
            }
        }
        .padding(.leading, AppConstants.Spacing.md)
        .padding(.trailing, input.text.isEmpty ? AppConstants.Spacing.md : 0)
        .glassEffect(.regular, in: .capsule)
    }
}

/// 工具组的按钮和标签始终保留，刷新只改变旋转、可用性和状态点。
private struct FavoriteRefreshToolbarButton: View {
    let viewModel: AppFavoriteModel
    let page: FavoritePageState
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isLive = page.segment == .live
        let request = page.manualRefresh
        let refreshing = request != nil
        let spinning = refreshing && !reduceMotion
        let busy = isLive ? viewModel.isFavoriteStatusRefreshing : viewModel.isCloudSyncing
        let icon = KubaiMenuTemplateImages.shared.refreshToolbarImage(displayScale: displayScale)
        Button {
            Task { await page.refreshFromButton(viewModel) }
        } label: {
            // 仅在转动时刷新图标。固定中心与角度，不给工具栏或状态点附加持续动画。
            TimelineView(.animation(paused: !spinning)) { context in
                let angle = spinning ? request?.angle(at: context.date) ?? 0 : 0
                icon.rotationEffect(.degrees(angle), anchor: .center)
            }
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .overlay(alignment: .topTrailing) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Circle()
                        .fill(AppConstants.Colors.accent)
                        .frame(width: 6, height: 6)
                        .offset(x: 2, y: -2)
                        .opacity(isLive && viewModel.shouldShowStaleRefreshIndicator(at: context.date) ? 1 : 0)
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(refreshing || busy || viewModel.isLoading)
        .accessibilityLabel(isLive ? "刷新收藏" : "同步收藏并刷新观看进度")
        .accessibilityValue(refreshing ? "正在刷新" : (isLive ? viewModel.relativeLastRefreshText() ?? "" : ""))
        .accessibilityIdentifier("favorite.toolbar.refresh")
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
