import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import Combine

private extension FocusedValues {
    @Entry var tvHomeRailFocused: Bool?
}

/// tvOS 的插件驱动首页。共享层负责内容、缓存和聚合，当前文件只拥有电视端布局、焦点和播放呈现。
struct TVHomeView: View {
    private let appViewModel: AppState
    private let enhancesArtwork: Bool

    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var model = PluginHomeFeedModel()
    @State private var railProjection = TVArrayProjection(TVHomeView.makePluginRails)
    @State private var artworkFilter = TVHomeArtworkFilter()
    @State private var artworkProcessor: TVHomeArtworkProcessor?
    @State private var playback: TVHomePlaybackCoordinator
    @State private var navigationPath: [PluginHomeCategoryRoute] = []
    @State private var manualRefreshTask: Task<Void, Never>?
    @State private var lastManualRefresh: ContinuousClock.Instant?
    @State private var selectedBannerID: String?
    @State private var autoplayProgress: CGFloat = 0
    @State private var isBannerTransitioning = false
    @State private var pendingBannerStep: Int?
    @State private var bannerTransitionGeneration = 0
    @State private var previousBanner: HomeBannerEntry?
    @State private var artworkProgress: CGFloat = 0
    @State private var artworkProgressOrigin: CGFloat = 0
    @State private var artworkPrefetchers: [ImagePrefetcher] = []
    @State private var heroHasFocus = false
    @FocusedValue(\.tvHomeRailFocused) private var railHasFocus: Bool?
    @State private var scrolledPastHeroControls = false
    @State private var credentialRevision = 0

    init(appViewModel: AppState, enhancesArtwork: Bool) {
        self.appViewModel = appViewModel
        self.enhancesArtwork = enhancesArtwork
        _playback = State(initialValue: TVHomePlaybackCoordinator(appViewModel: appViewModel))
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            GeometryReader { geometry in
                let artworkSize = CGSize(width: geometry.size.width, height: min(geometry.size.height * 0.92, 980))
                let viewportProcessor = enhancesArtwork
                    ? TVHomeArtworkProcessor(viewportSize: artworkSize, displayScale: displayScale)
                    : nil
                let filterRequest = TVHomeArtworkFilterRequest(
                    candidates: candidateArtworkItems, processor: viewportProcessor,
                    isActive: isHomeActive, isRefreshing: model.isRefreshing
                )
                let prefetchTrigger = TVHomeArtworkPrefetchTrigger(
                    items: neighborArtworkItems,
                    processor: viewportProcessor
                )
                ScrollViewReader { scrollProxy in
                    homeScrollView(artworkSize: artworkSize, processor: viewportProcessor)
                        .onChange(of: heroHasFocus) { _, isFocused in
                            guard isFocused else { return }
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                                scrollProxy.scrollTo("home-hero", anchor: .top)
                            }
                        }
                }
                .task(id: filterRequest) {
                    artworkProcessor = viewportProcessor
                    await artworkFilter.evaluate(filterRequest)
                }
                .onAppear {
                    prefetchNeighborArtwork(prefetchTrigger)
                }
                .onChange(of: prefetchTrigger) { _, trigger in
                    prefetchNeighborArtwork(trigger)
                }
            }
            .ignoresSafeArea(.container, edges: TVHomeMetrics.ignoredEdges)
            .navigationDestination(for: PluginHomeCategoryRoute.self) { route in
                TVHomeCategoryView(route: route, appViewModel: appViewModel, playback: playback)
                    .apiCredentialContentIdentity(pluginId: route.pluginId)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) {
            if manualRefreshTask != nil && isHomeActive {
                ProgressView("正在刷新推荐")
                    .font(TVTypography.cardMeta)
                    .padding(20)
                    .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                    .allowsHitTesting(false)
            }
        }
        .tvHomePlaybackPresentation(playback)
        .task(id: refreshTrigger) {
            let installedPluginIds = pluginAvailability.installedPluginIds
            let availabilityConfirmed = pluginAvailability.hasCheckedAvailability
            let context = await PluginHomeFeedRefreshContext.current(
                for: installedPluginIds
            )
            guard !Task.isCancelled else { return }
            async let homeRefresh: Void = model.refresh(
                installedPluginIds: installedPluginIds,
                availabilityConfirmed: availabilityConfirmed,
                context: context
            )
            async let favoriteRefresh: Void = refreshFavoritesIfNeeded()
            _ = await (homeRefresh, favoriteRefresh)
            guard !Task.isCancelled else { return }
            normalizeBannerSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: SimpleLiveNotificationNames.homeRefresh)) { _ in
            refreshHome()
        }
        .onChange(of: displayedBannerEntries.map(\.id)) { _, bannerIDs in
            if bannerIDs.isEmpty {
                heroHasFocus = false
            }
            normalizeBannerSelection()
        }
        .task(id: autoplayTrigger) {
            await runAutoplayIfNeeded()
        }
        .onDisappear {
            cancelManualRefresh()
            playback.cancelValidation()
            cancelPendingBannerTransition()
            artworkPrefetchers.forEach { $0.stop() }
            artworkPrefetchers = []
        }
        .onChange(of: navigationPath) { _, _ in
            playback.cancelValidation()
        }
        .onChange(of: isHomeActive) { _, active in
            if !active {
                cancelManualRefresh()
                cancelPendingBannerTransition()
            }
        }
        .onChange(of: playback.acceptsInput && scenePhase == .active) { _, active in
            if !active { playback.cancelValidation() }
        }
        .onChange(of: refreshTrigger) { _, _ in
            cancelManualRefresh()
            playback.cancelValidation()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .platformSessionMetadataDidChange)
                .receive(on: RunLoop.main)
                .compactMap { $0.object as? String }
        ) { pluginID in
            guard pluginAvailability.installedPluginIds.contains(pluginID) else { return }
            credentialRevision &+= 1
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .platformAPICredentialChanged)
                .compactMap { $0.object as? String }
                .receive(on: RunLoop.main)
        ) { pluginID in
            guard pluginAvailability.installedPluginIds.contains(pluginID) else { return }
            credentialRevision &+= 1
        }
    }
}

private extension TVHomeView {
    var isHomeActive: Bool {
        scenePhase == .active && navigationPath.isEmpty && playback.acceptsInput
    }

    var candidateArtworkItems: [TVHomeArtworkCandidate] {
        model.bannerEntries.compactMap(TVHomeArtworkFilter.candidate(for:))
    }

    var displayedBannerEntries: [HomeBannerEntry] {
        guard enhancesArtwork else { return model.bannerEntries }
        guard let artworkProcessor else { return [] }
        return model.bannerEntries.filter { artworkFilter.accepts($0, processor: artworkProcessor) }
    }

    var isAssessingFirstArtwork: Bool {
        guard enhancesArtwork, !model.bannerEntries.isEmpty, displayedBannerEntries.isEmpty else { return false }
        guard let artworkProcessor else { return true }
        return artworkFilter.hasPending(candidateArtworkItems, processor: artworkProcessor)
    }

    func homeScrollView(artworkSize: CGSize, processor: TVHomeArtworkProcessor?) -> some View {
        let rails = self.rails
        let cardWidth = TVLayout.roomCardWidth(in: artworkSize.width - 2 * TVLayout.horizontalSafeArea)
        let posterWidth = TVPosterLayout.cardWidth(in: artworkSize.width - 2 * TVLayout.horizontalSafeArea)
        // 没有通过画质检查的大图时，首个货架直接进入顶部安全区。
        let showsHero = !enhancesArtwork || !displayedBannerEntries.isEmpty || isAwaitingFirstContent || rails.isEmpty
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if showsHero {
                    heroStage(artworkSize: artworkSize, artworkProcessor: processor)
                        .id("home-hero")
                }
                ForEach(rails) { rail in
                    TVHomeRoomRail(
                        rail: rail,
                        cardWidth: rail.usesPosters ? posterWidth : cardWidth,
                        appViewModel: appViewModel,
                        onSeeAll: openCategory,
                        playback: playback
                    )
                    .focusedValue(\.tvHomeRailFocused, true)
                    .padding(.top, rail.id == rails.first?.id ? 0 : (rail.usesPosters ? TVPosterLayout.posterRowSpacing : TVLayout.gridCardSpacing))
                }
                if !model.failedPluginNames.isEmpty {
                    TVHomeFailureCard(
                        pluginNames: model.failedPluginNames,
                        isRefreshing: model.isRefreshing,
                        retry: refreshHome
                    )
                    .focusedValue(\.tvHomeRailFocused, true)
                    .padding(.horizontal, TVLayout.horizontalSafeArea)
                    .padding(.top, 32)
                }
            }
            .frame(width: artworkSize.width, alignment: .leading)
            .padding(.top, showsHero ? 0 : TVHomeMetrics.topInset)
            .padding(.bottom, TVLayout.verticalSafeArea)
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.frame(in: .scrollView(axis: .vertical)).minY < -40
            } action: { pastThreshold in
                scrolledPastHeroControls = pastThreshold
            }
        }
        .scrollClipDisabled()
        .background { TVCanvasBackground() }
        .accessibilityAction(named: "刷新推荐", refreshHome)
    }

    var refreshTrigger: TVHomeRefreshTrigger {
        TVHomeRefreshTrigger(
            installedPluginIds: pluginAvailability.installedPluginIds,
            availabilityConfirmed: pluginAvailability.hasCheckedAvailability,
            catalogRevision: pluginAvailability.catalogRevision,
            credentialRevision: credentialRevision
        )
    }

    var autoplayTrigger: TVHomeAutoplayTrigger {
        TVHomeAutoplayTrigger(
            bannerIDs: displayedBannerEntries.map(\.id),
            selectedBannerID: selectedBannerID,
            scenePhase: scenePhase,
            reduceMotion: reduceMotion,
            heroHasFocus: heroHasFocus && isHomeActive,
            isBannerTransitioning: isBannerTransitioning
        )
    }

    var neighborArtworkItems: [TVHomeArtworkCandidate] {
        guard isHomeActive else { return [] }
        let entries = displayedBannerEntries
        guard entries.count > 1 else { return [] }
        let index = entries.firstIndex(where: { $0.id == selectedBannerID }) ?? 0
        var items: [TVHomeArtworkCandidate] = []
        var seen = Set<TVHomeArtworkCandidate>()
        for step in [-1, 1] {
            let entry = entries[(index + step + entries.count) % entries.count]
            if enhancesArtwork {
                if let candidate = TVHomeArtworkFilter.candidate(for: entry), seen.insert(candidate).inserted {
                    items.append(candidate)
                }
                continue
            }
            var candidates = [entry.banner.imageURL].compactMap { $0 }
            if case .room(let room) = entry.banner.target,
               let cover = URL(string: room.roomCover), !room.roomCover.isEmpty {
                candidates.append(cover)
            }
            for url in candidates {
                let candidate = TVHomeArtworkCandidate(url: url, liveType: entry.liveType)
                if seen.insert(candidate).inserted {
                    items.append(candidate)
                }
            }
        }
        return items
    }

    func prefetchNeighborArtwork(_ trigger: TVHomeArtworkPrefetchTrigger) {
        artworkPrefetchers.forEach { $0.stop() }
        artworkPrefetchers = []
        guard !trigger.items.isEmpty else { return }
        var baseOptions = KingfisherManager.shared.defaultOptions + [.alsoPrefetchToMemory, .downloadPriority(0.25)]
        if let processor = trigger.processor {
            baseOptions += [
                .processor(processor),
                .cacheSerializer(TVHomeArtworkCacheSerializer.shared),
                .scaleFactor(1),
                .cacheOriginalImage,
                .onlyLoadFirstFrame
            ]
        }
        // Match the visible images' processor/cache keys and plugin image loading policy, including WebP.
        let groups = PluginImageLoading.prefetchGroups(
            trigger.items.map { (url: $0.url, liveType: $0.liveType, baseCacheKey: nil) }
        )
        artworkPrefetchers = groups.map { group in
            let prefetcher = ImagePrefetcher(
                sources: group.sources,
                options: baseOptions + group.options
            )
            prefetcher.maxConcurrentDownloads = 2
            prefetcher.start()
            return prefetcher
        }
    }

    var isAwaitingFirstContent: Bool {
        let hasConfiguredSources = !pluginAvailability.installedPluginIds.isEmpty
        return isAssessingFirstArtwork || (model.bannerEntries.isEmpty
            && model.sectionEntries.isEmpty
            && (
                !pluginAvailability.hasCheckedAvailability
                    || pluginAvailability.isChecking
                    || (hasConfiguredSources && !model.hasRestoredCache)
                    || (hasConfiguredSources && !model.hasLoaded)
            ))
    }

    var favoriteRail: TVHomeRailData? {
        let rooms = Array(appViewModel.favoriteViewModel.liveRoomList.prefix(10))
        guard !rooms.isEmpty else { return nil }
        return TVHomeRailData(
            id: "favorites",
            title: "我的收藏",
            subtitle: appViewModel.favoriteViewModel.isFavoriteStatusRefreshing ? "直播状态更新中" : nil,
            items: rooms.enumerated().map { index, room in
                TVHomeRailData.Item(id: appViewModel.favoriteViewModel.favoriteKey(for: room), index: index, room: room)
            },
            route: nil,
            playbackMode: .favorite
        )
    }

    var rails: [TVHomeRailData] {
        let pluginRails = railProjection.values(for: model.sectionEntries)
        guard let favoriteRail else { return pluginRails }
        return [favoriteRail] + pluginRails
    }

    static func makePluginRails(from entries: [HomeSectionEntry]) -> [TVHomeRailData] {
        entries.map { entry in
            let source = entry.section.personalized
                ? "为你推荐 · 来自 \(entry.pluginDisplayName)"
                : "来自 \(entry.pluginDisplayName)"
            let subtitle = entry.section.subtitle.flatMap { text in
                text.isEmpty ? nil : "\(source) · \(text)"
            } ?? source
            let route = entry.section.seeAllTarget.map {
                PluginHomeCategoryRoute(
                    pluginId: entry.pluginId,
                    liveType: entry.liveType,
                    category: $0,
                    fallbackTitle: entry.section.title
                )
            }
            return TVHomeRailData(
                id: entry.id,
                title: entry.section.title,
                subtitle: subtitle,
                items: entry.section.items.enumerated().map { index, item in
                    TVHomeRailData.Item(id: item.id, index: index, room: item.room)
                },
                route: route,
                playbackMode: .direct, usesPosters: entry.usesPosters
            )
        }
    }

    func heroStage(artworkSize: CGSize, artworkProcessor: TVHomeArtworkProcessor?) -> some View {
        let entries = displayedBannerEntries
        let activeBanner = entries.first { $0.id == selectedBannerID } ?? entries.first
        let canPageBanners = entries.count > 1
        let showsControls = railHasFocus != true && !scrolledPastHeroControls
        return ZStack(alignment: .bottomTrailing) {
            TVHomeHeroScrim(heroContentHeight: artworkSize.height) {
                if let activeBanner {
                    TVHomeHeroArtworkPages(
                        progress: artworkProgress,
                        origin: artworkProgressOrigin,
                        entry: activeBanner,
                        previousEntry: previousBanner,
                        artworkProcessor: artworkProcessor,
                        viewportSize: artworkSize,
                        reduceMotion: reduceMotion
                    )
                } else {
                    TVHomeHeroArtwork(entry: nil, processor: artworkProcessor)
                        .frame(width: artworkSize.width, height: artworkSize.height)
                }
            }

            if let activeBanner {
                // 翻页只切换图文，主按钮保留焦点，并始终打开当前选中项。
                TVHomeHeroContent(
                    entry: activeBanner,
                    canPageBanners: canPageBanners,
                    showsControls: showsControls,
                    onPrimaryAction: {
                        pendingBannerStep = nil
                        openHeroTarget(activeBanner)
                    },
                    onPreviousBanner: { moveBanner(by: -1) },
                    onNextBanner: { moveBanner(by: 1) },
                    onFocusChanged: updateHeroFocus
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

                if canPageBanners {
                    TVHomePageIndicator(entries: entries, selectedID: activeBanner.id, progress: autoplayProgress)
                        .padding(.trailing, TVLayout.horizontalSafeArea)
                        .padding(.bottom, TVLayout.verticalSafeArea)
                        .opacity(showsControls ? 1 : 0)
                        .animation(TVMotion.playerChrome(reduceMotion: reduceMotion), value: showsControls)
                        .allowsHitTesting(false)
                        .accessibilityHidden(!showsControls)
                }
            } else if isAwaitingFirstContent {
                TVHomeHeroLoadingContent()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                TVHomeEmptyHeroContent(isRefreshing: model.isRefreshing, retry: refreshHome)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(width: artworkSize.width, height: artworkSize.height)
        .clipped()
    }

    func openHeroTarget(_ entry: HomeBannerEntry) {
        guard isHomeActive else { return }
        switch entry.banner.target {
        case .room(let room):
            playback.open(room: room, rooms: [room], mode: .direct)
        case .category(let category):
            openCategory(
                PluginHomeCategoryRoute(
                    pluginId: entry.pluginId,
                    liveType: entry.liveType,
                    category: category,
                    fallbackTitle: entry.banner.title
                )
            )
        }
    }

    func openCategory(_ route: PluginHomeCategoryRoute) {
        guard isHomeActive else { return }
        playback.cancelValidation()
        navigationPath.append(route)
    }

    @MainActor
    func refreshFavoritesIfNeeded() async {
        // 首页切回不再每 60s 顺带全量刷新收藏；仅在冷启动尚未完成首次收藏加载时按刷新策略触发。
        guard appViewModel.favoriteViewModel.lastFavoriteRefreshTime == nil else { return }
        if appViewModel.favoriteViewModel.shouldSync(reason: .coldStart) {
            await appViewModel.favoriteViewModel.syncWithActor(reason: .coldStart)
        }
    }

    func refreshHome() {
        guard isHomeActive, manualRefreshTask == nil else { return }
        let now = ContinuousClock.now
        if let lastManualRefresh, lastManualRefresh.duration(to: now) < .seconds(1) { return }
        lastManualRefresh = now
        let trigger = refreshTrigger
        guard trigger.availabilityConfirmed, !model.isRefreshing else {
            playback.showRefreshing()
            return
        }
        manualRefreshTask = Task { @MainActor in
            defer {
                if !Task.isCancelled { manualRefreshTask = nil }
            }
            let context = await PluginHomeFeedRefreshContext.current(for: trigger.installedPluginIds)
            guard !Task.isCancelled, isHomeActive, trigger == refreshTrigger else { return }
            await model.refresh(
                installedPluginIds: trigger.installedPluginIds,
                availabilityConfirmed: trigger.availabilityConfirmed,
                context: context,
                force: true
            )
            guard !Task.isCancelled, isHomeActive, trigger == refreshTrigger else { return }
            if model.failedPluginNames.isEmpty {
                playback.show(success: true, title: "推荐已刷新")
            } else {
                playback.show(success: false, title: "部分推荐未能刷新")
            }
        }
    }

    func cancelManualRefresh() {
        manualRefreshTask?.cancel()
        manualRefreshTask = nil
    }

    func normalizeBannerSelection() {
        let entries = displayedBannerEntries
        guard !entries.isEmpty else {
            cancelPendingBannerTransition()
            selectedBannerID = nil
            return
        }
        if !entries.contains(where: { $0.id == selectedBannerID }) {
            cancelPendingBannerTransition()
            selectedBannerID = entries[0].id
        } else if let previousBanner, !entries.contains(where: { $0.id == previousBanner.id }) {
            cancelPendingBannerTransition()
        }
    }

    func updateHeroFocus(_ isFocused: Bool) {
        heroHasFocus = isFocused
        if !isFocused { pendingBannerStep = nil }
    }

    @MainActor
    func moveBanner(by step: Int) {
        let entries = displayedBannerEntries
        guard isHomeActive, entries.count > 1 else { return }
        let normalizedStep = step < 0 ? -1 : 1
        guard !isBannerTransitioning else {
            // Keep one pending remote intent, without stacking half-finished pages.
            pendingBannerStep = normalizedStep
            return
        }
        let currentIndex = entries.firstIndex(where: { $0.id == selectedBannerID }) ?? 0
        let nextIndex = (currentIndex + normalizedStep + entries.count) % entries.count

        guard !reduceMotion else {
            previousBanner = nil
            selectedBannerID = entries[nextIndex].id
            return
        }

        isBannerTransitioning = true
        let outgoingBanner = entries[currentIndex]
        // Alternate endpoints so the next animation needs no unrendered reset
        // or deferred task. Both images derive their position from this clock.
        artworkProgressOrigin = artworkProgress
        bannerTransitionGeneration &+= 1
        let generation = bannerTransitionGeneration
        withAnimation(.smooth(duration: 0.30), completionCriteria: .logicallyComplete) {
            previousBanner = outgoingBanner
            selectedBannerID = entries[nextIndex].id
            artworkProgress = 1 - artworkProgressOrigin
        } completion: {
            guard generation == bannerTransitionGeneration else { return }
            previousBanner = nil
            isBannerTransitioning = false
            let pendingStep = pendingBannerStep
            pendingBannerStep = nil
            if let pendingStep, heroHasFocus {
                moveBanner(by: pendingStep)
            }
        }
    }

    func cancelPendingBannerTransition() {
        bannerTransitionGeneration &+= 1
        previousBanner = nil
        pendingBannerStep = nil
        isBannerTransitioning = false
    }

    @MainActor
    func runAutoplayIfNeeded() async {
        let canAutoplay = displayedBannerEntries.count > 1
            && isHomeActive
            && !reduceMotion
            && heroHasFocus
            && !isBannerTransitioning

        var resetTransaction = Transaction()
        resetTransaction.disablesAnimations = true
        withTransaction(resetTransaction) {
            autoplayProgress = canAutoplay ? 0 : 1
        }

        guard canAutoplay else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        withAnimation(.linear(duration: TVHomeMetrics.autoplayInterval)) {
            autoplayProgress = 1
        }

        do {
            try await Task.sleep(for: .seconds(TVHomeMetrics.autoplayInterval))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        moveBanner(by: 1)
    }
}

enum TVHomeMetrics {
    // 侧栏折叠后仍占据左上角。旧系统保留原生顶栏提供的安全区。
    static var ignoredEdges: Edge.Set {
        if #available(tvOS 18.0, *) { return .all }
        return [.horizontal, .bottom]
    }

    static var topInset: CGFloat {
        if #available(tvOS 18.0, *) { return TVLayout.rootContentTopInset }
        return 0
    }

    static let heroContentBottomInset: CGFloat = 96
    static let bannerFocusProxyWidth: CGFloat = 72
    static let bannerFocusProxyHeight: CGFloat = TVLayout.defaultControlHeight
    static let autoplayInterval: TimeInterval = 6
}

private struct TVHomeRefreshTrigger: Hashable {
    let installedPluginIds: [String]
    let availabilityConfirmed: Bool
    let catalogRevision: UInt
    let credentialRevision: Int
}

private struct TVHomeAutoplayTrigger: Hashable {
    let bannerIDs: [String]
    let selectedBannerID: String?
    let scenePhase: ScenePhase
    let reduceMotion: Bool
    let heroHasFocus: Bool
    let isBannerTransitioning: Bool
}

private struct TVHomeArtworkPrefetchTrigger: Equatable {
    let items: [TVHomeArtworkCandidate]
    let processor: TVHomeArtworkProcessor?
}
