//
//  HomeView.swift
//  AngelLive
//
//  插件驱动的 iOS 首页：焦点内容、本地收藏和插件直播分区。
//

import AngelLiveCore
import AngelLiveDependencies
import Combine
import SharedAssets
import SwiftUI

struct HomeView: View {
    private var posterEnvironment = PosterGridEnvironment()
    private let usesPersistedPlatformSelection: Bool

    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.presentToast) private var presentToast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(HomePagePreference.selectedPluginStorageKey, store: .shared)
    private var selectedPluginId = ""

    @State private var viewModel = HomeViewModel()
    @State private var navigationState = LiveRoomNavigationState()
    @State private var homeNavigationModel = HomeNavigationModel()
    @State private var credentialRevision = 0
    @Namespace private var roomTransitionNamespace

    init(usesPersistedPlatformSelection: Bool = true) {
        self.usesPersistedPlatformSelection = usesPersistedPlatformSelection
    }

    var body: some View {
        playerPresentation
            .task(id: HomeFeedRefreshTrigger(
                installedPluginIds: pluginAvailability.installedPluginIds,
                availabilityConfirmed: pluginAvailability.hasCheckedAvailability,
                catalogRevision: pluginAvailability.catalogRevision,
                credentialRevision: credentialRevision
            )) {
                let installedPluginIds = pluginAvailability.installedPluginIds
                let availabilityConfirmed = pluginAvailability.hasCheckedAvailability
                viewModel.selectPlatform(pluginId: persistedPluginId)
                async let favoriteRefresh: Void = refreshFavoritesIfNeeded()
                let context = await PluginHomeFeedRefreshContext.current(for: installedPluginIds)
                guard !Task.isCancelled else {
                    _ = await favoriteRefresh
                    return
                }
                async let feedRefresh: Void = viewModel.refresh(
                    installedPluginIds: installedPluginIds,
                    availabilityConfirmed: availabilityConfirmed,
                    context: context
                )
                _ = await (feedRefresh, favoriteRefresh)
                viewModel.selectPlatform(pluginId: persistedPluginId)

                if usesPersistedPlatformSelection {
                    let normalizedPluginId = viewModel.selectedPluginId ?? ""
                    if normalizedPluginId != selectedPluginId {
                        selectedPluginId = normalizedPluginId
                    }
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .platformSessionMetadataDidChange)
                    .receive(on: RunLoop.main)
                    .compactMap { $0.object as? String }
            ) { pluginId in
                if pluginAvailability.installedPluginIds.contains(pluginId) {
                    credentialRevision &+= 1
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .platformAPICredentialChanged)
                    .compactMap { $0.object as? String }
                    .receive(on: RunLoop.main)
            ) { pluginId in
                if pluginAvailability.installedPluginIds.contains(pluginId) {
                    credentialRevision &+= 1
                }
            }
            .onChange(of: selectedPluginId) { _, _ in
                if usesPersistedPlatformSelection {
                    viewModel.selectPlatform(pluginId: persistedPluginId)
                }
            }
    }
}

private extension HomeView {
    var persistedPluginId: String? {
        guard usesPersistedPlatformSelection else { return nil }
        return selectedPluginId.isEmpty ? nil : selectedPluginId
    }

    var playerPresentation: some View {
        homeNavigation
            .roomPlayerZoomCover(navigationState, namespace: roomTransitionNamespace) { route in
                playerDestination(route)
            }
    }

    var homeNavigation: some View {
        NavigationStack {
            GeometryReader { geometry in
                homeNavigationContent(
                    containerSize: geometry.size,
                    safeAreaInsets: geometry.safeAreaInsets
                )
            }
            .tabBarVisibilityRoot()
        }
    }

    func homeNavigationContent(containerSize: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        let showsNavigationTitle = homeNavigationModel.showsNavigationTitle
        return homeScrollView(containerSize: containerSize, safeAreaInsets: safeAreaInsets)
            .navigationTitle(showsNavigationTitle ? "首页" : "")
            .navigationBarTitleDisplayMode(.inline)
            // Keep the native bar's geometry stable while its title/background
            // change; hiding the bar itself would feed inset changes back into
            // the scroll offset used to decide visibility.
            .toolbar(.visible, for: .navigationBar)
            .homeNavigationEdgeEffect(isScrolled: showsNavigationTitle)
            .roomPlayerPushDestination(navigationState) { route in
                playerDestination(route)
            }
    }

    func homeScrollView(containerSize: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        let containerWidth = containerSize.width
        let posterMetrics = posterEnvironment.metrics(in: containerWidth)
        let featuredCardWidth = featuredRoomCardWidth(for: containerWidth)
        let compactCardWidth = compactRoomCardWidth(for: containerWidth)
        // Use the selection/catalog, not the number of completed requests, so
        // a slow source cannot switch the aggregate feed between rails and grid.
        let showsSingleSource = viewModel.selectedPluginId != nil || viewModel.platformOptions.count == 1
        let gridColumnCount = showsSingleSource ? homeGridColumnCount(for: containerWidth) : nil
        let pluginCardWidth = gridColumnCount.map { columns in
            (containerWidth - posterMetrics.horizontalPadding * 2
                - AppConstants.Spacing.md * CGFloat(columns - 1)) / CGFloat(columns)
        } ?? featuredCardWidth
        let hasConfiguredHomeSources = !pluginAvailability.installedPluginIds.isEmpty
        let isAwaitingFirstContent = viewModel.bannerEntries.isEmpty
            && viewModel.sectionEntries.isEmpty
            && (
                !pluginAvailability.hasCheckedAvailability
                    || pluginAvailability.isChecking
                    || (hasConfiguredHomeSources && !viewModel.hasRestoredCache)
                    || (hasConfiguredHomeSources && !viewModel.hasLoaded)
            )

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !viewModel.bannerEntries.isEmpty {
                    HomeHeroCarousel(
                        entries: viewModel.bannerEntries,
                        containerSize: containerSize,
                        safeAreaInsets: safeAreaInsets,
                        navigationModel: homeNavigationModel,
                        onOpenRoom: { room, rooms in
                            openRoom(room, rooms: rooms, mode: .direct)
                        }
                    )
                } else if isAwaitingFirstContent {
                    HomeHeroLoadingCard(containerSize: containerSize)
                } else {
                    HomeCompactHeader()
                }

                HomeFavoriteSection(
                    cardWidth: featuredCardWidth,
                    safeAreaInsets: safeAreaInsets,
                    namespace: roomTransitionNamespace,
                    onSelect: { room in
                        openRoom(room, mode: .local)
                    }
                )

                if let firstPluginSection = viewModel.sectionEntries.first,
                   !firstPluginSection.section.items.isEmpty {
                    HomePluginRoomSection(
                        entry: firstPluginSection,
                        cardWidth: pluginCardWidth,
                        safeAreaInsets: safeAreaInsets,
                        gridColumnCount: gridColumnCount,
                        posterMetrics: posterMetrics,
                        namespace: roomTransitionNamespace,
                        onSelect: { room, rooms, sourceID in
                            openRoom(room, rooms: rooms, mode: .direct, transitionSourceID: sourceID)
                        }
                    )
                    .modifier(HomeAfterFavoritesPadding(whenEmpty: HomeNavigationMetrics.heroSectionSpacingAdjustment))
                }

                ForEach(viewModel.sectionEntries.dropFirst()) { entry in
                    HomePluginRoomSection(
                        entry: entry,
                        cardWidth: pluginCardWidth,
                        safeAreaInsets: safeAreaInsets,
                        gridColumnCount: gridColumnCount,
                        posterMetrics: posterMetrics,
                        namespace: roomTransitionNamespace,
                        onSelect: { room, rooms, sourceID in
                            openRoom(room, rooms: rooms, mode: .direct, transitionSourceID: sourceID)
                        }
                    )
                }

                if isAwaitingFirstContent {
                    HomeRoomSectionsLoading(
                        featuredCardWidth: featuredCardWidth,
                        compactCardWidth: compactCardWidth,
                        safeAreaInsets: safeAreaInsets,
                        posterMetrics: posterMetrics,
                        showsSingleSource: showsSingleSource,
                        posterSources: viewModel.platformOptions.filter {
                            viewModel.selectedPluginId == nil || $0.pluginId == viewModel.selectedPluginId
                        }.prefix(2).map { PlatformHostBehavior.isOnDemand($0.liveType) }
                    )
                    .modifier(HomeAfterFavoritesPadding(whenEmpty: -44))
                }

                if !viewModel.failedPluginNames.isEmpty {
                    HomeFeedFailureCard(
                        pluginNames: viewModel.failedPluginNames,
                        isRefreshing: viewModel.isRefreshing,
                        retry: refreshHome
                    )
                }
            }
            .environment(\.homePageMargin, posterMetrics.horizontalPadding)
            .frame(width: containerWidth)
            .padding(.leading, safeAreaInsets.leading)
            .padding(.trailing, safeAreaInsets.trailing)
            .padding(.bottom, 128)
            .background {
                HomeScrollOffsetProbe(onChange: homeNavigationModel.updateScrollMetrics)
                    .frame(width: 0, height: 0)
            }
            .background {
                AngelHaloRefreshIndicator(
                    bridge: homeNavigationModel.pullRefreshBridge,
                    overBrightContent: !viewModel.bannerEntries.isEmpty,
                    hasNewlyLiveProvider: {
                        viewModel.selectedPluginId == nil && favoriteModel.hasNewlyLiveRoomsFromLastRefresh
                    }
                )
                .frame(width: 0, height: 0)
            }
        }
        // The canvas can paint beneath the system bars; its vertical scroll bounds stay in the safe area.
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .scrollClipDisabled()
        .padding(.leading, -safeAreaInsets.leading)
        .padding(.trailing, -safeAreaInsets.trailing)
        .background(AppConstants.Colors.primaryBackground)
        .refreshable {
            await refreshAll()
        }
        .navigationDestination(for: HomeCategoryRoute.self) { route in
            HomeCategoryView(
                route: route,
                namespace: roomTransitionNamespace
            )
            .apiCredentialContentIdentity(pluginId: route.pluginId)
        }
    }

    func featuredRoomCardWidth(for containerWidth: CGFloat) -> CGFloat {
        let available = containerWidth - 2 * PosterGridMetrics.pageMargin(for: containerWidth)
        return min(max((available - AppConstants.Spacing.md) / 1.72, 164), 300)
    }

    func homeGridColumnCount(for containerWidth: CGFloat) -> Int {
        if dynamicTypeSize.isAccessibilitySize || containerWidth < 350 { return 1 }
        return max(2, Int(containerWidth / 250))
    }

    func compactRoomCardWidth(for containerWidth: CGFloat) -> CGFloat {
        let available = containerWidth - 2 * PosterGridMetrics.pageMargin(for: containerWidth)
        return min(max((available - AppConstants.Spacing.lg) / 2.05, 156), 240)
    }

    @ViewBuilder
    func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route)
        .roomEntryTransition(route.animation)
        .tabBarHidden()
    }

    func openRoom(_ room: LiveModel, rooms: [LiveModel] = [], mode: HomeRoomOpenMode, transitionSourceID: String? = nil) {
        switch mode {
        case .direct:
            navigationState.navigate(to: room, category: .init(rooms: rooms), transitionSourceID: transitionSourceID)
        case .local:
            if room.liveState == LiveState.close.rawValue,
               !VodRouting.declaresVod(room), !ShortDramaRouting.isShortDrama(room),
               !PlatformHostBehavior.isPlayableRoom(room) {
                presentToast(ToastValue(icon: Image(systemName: "tv.slash"), message: "主播已下播"))
            } else {
                navigationState.navigate(to: room, category: .init(rooms: rooms), transitionSourceID: transitionSourceID)
            }
        }
    }

    @MainActor
    func refreshFavoritesIfNeeded() async {
        // 首页切回不再每 60s 顺带全量刷新收藏；仅在冷启动尚未完成首次收藏加载时按刷新策略触发。
        guard favoriteModel.lastFavoriteRefreshTime == nil else { return }
        if favoriteModel.shouldSync(reason: .coldStart) {
            await favoriteModel.syncWithActor(reason: .coldStart)
        }
    }

    func refreshHome() {
        Task {
            let installedPluginIds = pluginAvailability.installedPluginIds
            let context = await PluginHomeFeedRefreshContext.current(for: installedPluginIds)
            guard !Task.isCancelled else { return }
            await viewModel.refresh(
                installedPluginIds: installedPluginIds,
                availabilityConfirmed: pluginAvailability.hasCheckedAvailability,
                context: context,
                force: true,
                scopedToSelectedPlugin: true
            )
        }
    }

    @MainActor
    func refreshAll() async {
        let bridge = homeNavigationModel.pullRefreshBridge
        guard !bridge.isRefreshing else { return }
        bridge.beginRefreshing()
        defer {
            bridge.endRefreshing()
        }
        await AngelHaloRefreshPacing.run(
            scrollViewIDProvider: { bridge.scrollViewID },
            onWillComplete: { outcome in
                bridge.willComplete(outcome: outcome)
            },
            operation: {
                let installedPluginIds = pluginAvailability.installedPluginIds
                let context = await PluginHomeFeedRefreshContext.current(for: installedPluginIds)
                guard !Task.isCancelled else { return .failure }
                await viewModel.refresh(
                    installedPluginIds: installedPluginIds,
                    availabilityConfirmed: pluginAvailability.hasCheckedAvailability,
                    context: context,
                    force: true,
                    scopedToSelectedPlugin: true
                )
                // 单平台筛选时下拉仅刷新当前平台，不顺带全量扫收藏。
                if viewModel.selectedPluginId == nil {
                    await favoriteModel.pullToRefresh()
                }
                let failedAllSelected = viewModel.selectedPluginId != nil && !viewModel.failedPluginNames.isEmpty
                let failedEntireFeed = !viewModel.failedPluginNames.isEmpty
                    && viewModel.sectionEntries.isEmpty
                    && viewModel.bannerEntries.isEmpty
                return (failedAllSelected || failedEntireFeed) ? .failure : .success
            }
        )
    }
}

private enum HomeRoomOpenMode {
    case direct
    case local
}

private struct HomeFeedRefreshTrigger: Hashable {
    let installedPluginIds: [String]
    let availabilityConfirmed: Bool
    let catalogRevision: UInt
    let credentialRevision: Int
}

private extension View {
    @ViewBuilder
    func homeNavigationEdgeEffect(isScrolled: Bool) -> some View {
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectHidden(!isScrolled, for: .top)
                .scrollEdgeEffectHidden(true, for: .horizontal)
                .toolbarBackground(isScrolled ? .automatic : .hidden, for: .navigationBar)
        } else {
            self
                .toolbarBackground(isScrolled ? .visible : .hidden, for: .navigationBar)
        }
    }

}
