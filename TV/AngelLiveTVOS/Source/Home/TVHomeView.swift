import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI
import Combine

private extension FocusedValues {
    @Entry var tvHomeRailFocused: Bool?
}

extension Array where Element == LiveModel {
    // Keep the original collection and look up each room on demand, including on tvOS 17.
    var tvIndexedRooms: some RandomAccessCollection<(offset: Int, element: LiveModel)> {
        indices.lazy.map { (offset: $0, element: self[$0]) }
    }
}

/// Each view retains only the projection of its current immutable array.
@MainActor
final class TVFullUIArrayProjection<Input, Output> {
    private let build: @MainActor ([Input]) -> [Output]
    private var snapshot: (source: [Input], result: [Output])?

    init(_ build: @escaping @MainActor ([Input]) -> [Output]) {
        self.build = build
    }

    func values(for source: [Input]) -> [Output] {
        if let snapshot, source.isTriviallyIdentical(to: snapshot.source) { return snapshot.result }
        let result = build(source)
        snapshot = (source, result)
        return result
    }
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
    @State private var railProjection = TVFullUIArrayProjection(TVHomeView.makePluginRails)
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
    @State private var artworkPrefetcher: ImagePrefetcher?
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
                    urls: candidateArtworkURLs, processor: viewportProcessor,
                    isActive: isHomeActive, isRefreshing: model.isRefreshing
                )
                let prefetchTrigger = TVHomeArtworkPrefetchTrigger(urls: neighborArtworkURLs, processor: viewportProcessor)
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
                    .font(TVFullUIType.cardMeta)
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
            artworkPrefetcher?.stop()
            artworkPrefetcher = nil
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

    var candidateArtworkURLs: [URL] {
        model.bannerEntries.compactMap(TVHomeArtworkFilter.artworkURL(for:))
    }

    var displayedBannerEntries: [HomeBannerEntry] {
        guard enhancesArtwork else { return model.bannerEntries }
        guard let artworkProcessor else { return [] }
        return model.bannerEntries.filter { artworkFilter.accepts($0, processor: artworkProcessor) }
    }

    var isAssessingFirstArtwork: Bool {
        guard enhancesArtwork, !model.bannerEntries.isEmpty, displayedBannerEntries.isEmpty else { return false }
        guard let artworkProcessor else { return true }
        return artworkFilter.hasPending(candidateArtworkURLs, processor: artworkProcessor)
    }

    func homeScrollView(artworkSize: CGSize, processor: TVHomeArtworkProcessor?) -> some View {
        let rails = self.rails
        let cardWidth = TVFullUILayout.roomCardWidth(in: artworkSize.width - 2 * TVFullUILayout.horizontalSafeArea)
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
                        cardWidth: cardWidth,
                        appViewModel: appViewModel,
                        onSeeAll: openCategory,
                        playback: playback
                    )
                    .focusedValue(\.tvHomeRailFocused, true)
                    .padding(.top, rail.id == rails.first?.id ? 0 : TVFullUILayout.gridCardSpacing)
                }
                if !model.failedPluginNames.isEmpty {
                    TVHomeFailureCard(
                        pluginNames: model.failedPluginNames,
                        isRefreshing: model.isRefreshing,
                        retry: refreshHome
                    )
                    .focusedValue(\.tvHomeRailFocused, true)
                    .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
                    .padding(.top, 32)
                }
            }
            .frame(width: artworkSize.width, alignment: .leading)
            .padding(.top, showsHero ? 0 : TVHomeMetrics.topInset)
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
            .onGeometryChange(for: Bool.self) { geometry in
                geometry.frame(in: .scrollView(axis: .vertical)).minY < -40
            } action: { pastThreshold in
                scrolledPastHeroControls = pastThreshold
            }
        }
        .scrollClipDisabled()
        .background { TVFullUICanvasBackground() }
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

    var neighborArtworkURLs: [URL] {
        guard isHomeActive else { return [] }
        let entries = displayedBannerEntries
        guard entries.count > 1 else { return [] }
        let index = entries.firstIndex(where: { $0.id == selectedBannerID }) ?? 0
        var urls: [URL] = []
        var seen = Set<URL>()
        for step in [-1, 1] {
            let entry = entries[(index + step + entries.count) % entries.count]
            if enhancesArtwork {
                if let url = TVHomeArtworkFilter.artworkURL(for: entry), seen.insert(url).inserted {
                    urls.append(url)
                }
                continue
            }
            var candidates = [entry.banner.imageURL].compactMap { $0 }
            if case .room(let room) = entry.banner.target,
               let cover = URL(string: room.roomCover), !room.roomCover.isEmpty {
                candidates.append(cover)
            }
            for url in candidates where seen.insert(url).inserted {
                urls.append(url)
            }
        }
        return urls
    }

    func prefetchNeighborArtwork(_ trigger: TVHomeArtworkPrefetchTrigger) {
        artworkPrefetcher?.stop()
        artworkPrefetcher = nil
        guard !trigger.urls.isEmpty else { return }
        var options = KingfisherManager.shared.defaultOptions + [.alsoPrefetchToMemory, .downloadPriority(0.25)]
        if let processor = trigger.processor {
            options += [
                .processor(processor),
                .cacheSerializer(TVHomeArtworkCacheSerializer.shared),
                .scaleFactor(1),
                .cacheOriginalImage,
                .onlyLoadFirstFrame
            ]
        }
        // Match the visible images' processor/cache keys, including WebP.
        let prefetcher = ImagePrefetcher(
            urls: trigger.urls,
            options: options
        )
        prefetcher.maxConcurrentDownloads = 2
        artworkPrefetcher = prefetcher
        prefetcher.start()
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
        let rooms = Array(appViewModel.favoriteViewModel.roomList.prefix(10))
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
                playbackMode: .direct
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
                        .padding(.trailing, TVFullUILayout.horizontalSafeArea)
                        .padding(.bottom, TVFullUILayout.verticalSafeArea)
                        .opacity(showsControls ? 1 : 0)
                        .animation(TVFullUIMotion.playerChrome(reduceMotion: reduceMotion), value: showsControls)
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
        if appViewModel.favoriteViewModel.shouldSync() {
            await appViewModel.favoriteViewModel.syncWithActor()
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

@Animatable
private struct TVHomeHeroArtworkPages: View {
    var progress: CGFloat
    @AnimatableIgnored var origin: CGFloat
    @AnimatableIgnored var entry: HomeBannerEntry
    @AnimatableIgnored var previousEntry: HomeBannerEntry?
    @AnimatableIgnored var artworkProcessor: TVHomeArtworkProcessor?
    @AnimatableIgnored var viewportSize: CGSize
    @AnimatableIgnored var reduceMotion: Bool

    var body: some View {
        let distinctPrevious = previousEntry.flatMap { $0.id == entry.id ? nil : $0 }
        let entries = [distinctPrevious, entry].compactMap { $0 }
        let fraction = distinctPrevious == nil || reduceMotion ? 1 : min(abs(progress - origin), 1)
        ZStack {
            ForEach(entries) { page in
                let isCurrent = page.id == entry.id
                let depth = isCurrent ? 1 - fraction : fraction
                // 保留不透明底图，避免两图同时半透明时透出黑底。
                TVHomeHeroArtwork(entry: page, processor: artworkProcessor)
                    .frame(width: viewportSize.width, height: viewportSize.height)
                    .scaleEffect(reduceMotion ? 1 : 1.10 - 0.012 * depth)
                    .opacity(isCurrent ? Double(fraction) : 1)
                    .transition(.identity)
                    .zIndex(isCurrent ? 1 : 0)
            }
        }
        .frame(width: viewportSize.width, height: viewportSize.height)
        .clipped()
    }
}

private extension View {
    func tvHomeHeroTextShadow() -> some View {
        shadow(
            color: .black.opacity(0.48),
            radius: 6,
            x: 0,
            y: 2
        )
    }
}

private struct TVHomeHeroArtwork: View {
    let entry: HomeBannerEntry?
    let processor: TVHomeArtworkProcessor?

    private var roomCoverURL: URL? {
        guard let entry, case .room(let room) = entry.banner.target, !room.roomCover.isEmpty else {
            return nil
        }
        return URL(string: room.roomCover)
    }

    var body: some View {
        ZStack {
            TVHomeHeroArtworkPlaceholder()

            if let processor {
                if let entry, let url = TVHomeArtworkFilter.artworkURL(for: entry) {
                    artworkImage(url, processor: processor)
                        .resizable()
                        .scaledToFill()
                        .transition(.identity)
                }
            } else {
                if let roomCoverURL {
                    KFImage(roomCoverURL)
                        .resizable()
                        .scaledToFill()
                        .transition(.identity)
                }
                if let imageURL = entry?.banner.imageURL {
                    KFImage(imageURL)
                        .placeholder { Color.clear }
                        .resizable()
                        .scaledToFill()
                        .transition(.identity)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func artworkImage(_ url: URL, processor: TVHomeArtworkProcessor) -> KFImage {
        let image = KFImage(url)
        let fallback = roomCoverURL.flatMap { $0 == url ? nil : $0 }
        image.options.onlyLoadFirstFrame = true
        return image
            .alternativeSources(fallback.map { [.network($0)] })
            .setProcessor(processor)
            .serialize(by: TVHomeArtworkCacheSerializer.shared)
            .scaleFactor(1)
            .cacheOriginalImage()
            .visibleContentLoadingPolicy()
    }
}

private struct TVHomeHeroArtworkPlaceholder: View {
    var body: some View {
        // Keep missing or unavailable artwork distinct from a black frame.
        // The entry's own caption and playback action remain available above it.
        LinearGradient(
            colors: [Color.secondary.opacity(0.35), Color.secondary.opacity(0.12)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .background(Color.shared("sl-background"))
        .overlay {
            Image(systemName: "photo")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }
}

private struct TVHomeHeroScrim<Artwork: View>: View {
    let heroContentHeight: CGFloat
    @ViewBuilder let artwork: () -> Artwork

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let contrastBoost = colorSchemeContrast == .increased || reduceTransparency ? 0.10 : 0

        ZStack(alignment: .topLeading) {
            artwork()

            LinearGradient(
                colors: [.black.opacity(0.42), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 120)
            .ignoresSafeArea()

            EllipticalGradient(
                stops: [
                    .init(color: .black.opacity(0.80 + contrastBoost), location: 0),
                    .init(color: .black.opacity(0.77 + contrastBoost), location: 0.20),
                    .init(color: .black.opacity(0.70 + contrastBoost), location: 0.40),
                    .init(color: .black.opacity(0.54 + contrastBoost), location: 0.60),
                    .init(color: .black.opacity(0.22 + contrastBoost * 0.5), location: 0.80),
                    .init(color: .black.opacity(0.03), location: 0.92),
                    .init(color: .clear, location: 1)
                ],
                center: UnitPoint(x: 0.03, y: 0.5),
                startRadiusFraction: 0,
                endRadiusFraction: 0.5
            )
            .frame(height: heroContentHeight)
            .scaleEffect(x: 1.45, y: 1.2, anchor: .topLeading)
            .offset(y: heroContentHeight * 0.20)
        }
        // 海报、占位和暗色遮罩一起淡出，底边直接露出下方内容行共用的画布。
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white.opacity(0.72 - contrastBoost), location: 0.30),
                    .init(color: .white.opacity(0.14 - contrastBoost), location: 0.68),
                    .init(color: .clear, location: 1)
                ],
                startPoint: UnitPoint(x: 0.5, y: 0.74),
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TVHomeHeroContent: View {
    enum FocusedControl: Hashable {
        case previousBanner
        case primary
        case nextBanner
    }

    let entry: HomeBannerEntry
    let canPageBanners: Bool
    let showsControls: Bool
    let onPrimaryAction: () -> Void
    let onPreviousBanner: () -> Void
    let onNextBanner: () -> Void
    let onFocusChanged: (Bool) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedControl: FocusedControl?

    private var primaryTitle: String {
        switch entry.banner.target {
        case .room: "立即观看"
        case .category: "查看分类"
        }
    }

    private var primarySymbol: String {
        switch entry.banner.target {
        case .room: "play.fill"
        case .category: "rectangle.grid.2x2.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)

            ZStack(alignment: .bottomLeading) {
                ForEach([entry]) { captionEntry in
                    TVHomeHeroCaption(entry: captionEntry)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }

            HStack(spacing: 0) {
                if canPageBanners {
                    pagingFocusProxy(for: .previousBanner)
                }

                Button(action: onPrimaryAction) {
                    Label(primaryTitle, systemImage: primarySymbol)
                        .frame(minWidth: 164)
                }
                // 只淡出胶囊的绘制内容，保留货架向上返回的原生焦点目标。
                .buttonStyle(TVFullUIPillButtonStyle(
                    idleFill: reduceTransparency ? TVFullUISurface.focusForeground : .white.opacity(0.18),
                    isVisible: showsControls
                ))
                .focusEffectDisabled()
                .focused($focusedControl, equals: .primary)
                .accessibilityLabel("\(primaryTitle)，\(entry.banner.title)")
                .accessibilityActions {
                    if canPageBanners {
                        Button("上一项", action: onPreviousBanner)
                        Button("下一项", action: onNextBanner)
                    }
                }

                if canPageBanners {
                    pagingFocusProxy(for: .nextBanner)
                }
            }
            .offset(x: canPageBanners ? -TVHomeMetrics.bannerFocusProxyWidth : 0)
            .padding(.top, 32)
        }
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.bottom, TVHomeMetrics.heroContentBottomInset)
        .defaultFocus($focusedControl, .primary)
        .onChange(of: focusedControl) { previousControl, newControl in
            onFocusChanged(newControl != nil)
            switch newControl {
            case .previousBanner:
                if previousControl == .primary { onPreviousBanner() }
                focusedControl = .primary
            case .nextBanner:
                if previousControl == .primary { onNextBanner() }
                focusedControl = .primary
            case .primary, nil:
                break
            }
        }
    }

    private func pagingFocusProxy(for control: FocusedControl) -> some View {
        Rectangle()
            .fill(.black.opacity(0.001))
            .frame(
                width: TVHomeMetrics.bannerFocusProxyWidth,
                height: TVHomeMetrics.bannerFocusProxyHeight
            )
            .contentShape(Rectangle())
            .focusable(focusedControl != nil)
            .focusEffectDisabled()
            .focused($focusedControl, equals: control)
            .accessibilityHidden(true)
    }
}

private struct TVHomeHeroCaption: View {
    let entry: HomeBannerEntry
    @ScaledMetric(relativeTo: .callout) private var sourceSize: CGFloat = 26
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var detailSize: CGFloat = 30

    private var originalRoomTitle: String? {
        guard case .room(let room) = entry.banner.target else { return nil }
        let title = room.roomTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let bannerTitle = entry.banner.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !bannerTitle.isEmpty, title == bannerTitle else { return nil }
        return room.roomTitle
    }

    private var detailText: String? {
        if case .room(let room) = entry.banner.target {
            let name = room.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        let subtitle = entry.banner.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return subtitle.flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("来自")
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize()
                Text(entry.pluginDisplayName)
                    .foregroundStyle(SharedAssets.Colors.appAccent)
            }
            .font(.system(size: sourceSize, weight: .medium))
            .lineLimit(1)
            .frame(maxWidth: 820, alignment: .leading)
            .tvHomeHeroTextShadow()

            Group {
                if let originalRoomTitle {
                    TranslatedRoomTitle(originalRoomTitle)
                } else {
                    Text(entry.banner.title.isEmpty ? entry.pluginDisplayName : entry.banner.title)
                }
            }
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.top, 16)
                .tvHomeHeroTextShadow()

            if let detailText {
                Text(detailText)
                    .font(.system(size: detailSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(2)
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.top, 12)
                    .tvHomeHeroTextShadow()
            }
        }
    }
}

private struct TVHomePageIndicator: View {
    let entries: [HomeBannerEntry]
    let selectedID: String
    let progress: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleEntries: ArraySlice<HomeBannerEntry> {
        guard entries.count > 7,
              let selectedIndex = entries.firstIndex(where: { $0.id == selectedID }) else {
            return entries[...]
        }
        let start = min(max(selectedIndex - 3, 0), entries.count - 7)
        return entries[start..<(start + 7)]
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left")
            ForEach(visibleEntries) { entry in
                TVHomePageProgressCapsule(
                    isSelected: entry.id == selectedID,
                    progress: entry.id == selectedID ? progress : 0
                )
            }
            Image(systemName: "chevron.right")
        }
        .font(TVFullUIType.cardMeta)
        .foregroundStyle(.secondary)
        .frame(height: 34)
        .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: selectedID)
        .accessibilityElement()
        .accessibilityLabel("焦点内容")
        .accessibilityValue(pageDescription)
    }

    private var pageDescription: String {
        let index = entries.firstIndex(where: { $0.id == selectedID }).map { $0 + 1 } ?? 1
        return "第 \(index) 项，共 \(entries.count) 项"
    }
}

private struct TVHomePageProgressCapsule: View {
    let isSelected: Bool
    let progress: CGFloat

    private let capsuleWidth: CGFloat = 38
    private let capsuleHeight: CGFloat = 10

    private var clampedProgress: CGFloat {
        min(max(progress, 0), 1)
    }

    private var fillWidth: CGFloat {
        guard isSelected else { return 0 }
        return capsuleHeight
            + (capsuleWidth - capsuleHeight) * clampedProgress
    }

    var body: some View {
        RoundedRectangle(
            cornerRadius: capsuleHeight / 2,
            style: .continuous
        )
        .fill(.white.opacity(0.38))
        .overlay(alignment: .leading) {
            RoundedRectangle(
                cornerRadius: capsuleHeight / 2,
                style: .continuous
            )
            .fill(.white.opacity(0.92))
            .frame(width: fillWidth, height: capsuleHeight)
        }
        .frame(
            width: isSelected ? capsuleWidth : capsuleHeight,
            height: capsuleHeight
        )
        .clipShape(
            RoundedRectangle(
                cornerRadius: capsuleHeight / 2,
                style: .continuous
            )
        )
    }
}

private struct TVHomeSeeAllButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Surface(isPressed: configuration.isPressed))
    }

    private struct Surface: ViewModifier {
        let isPressed: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            content
                .font(dynamicTypeSize.isAccessibilitySize
                      ? .body.weight(.semibold) : .system(size: 23, weight: .semibold))
                .padding(.horizontal, 20)
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 8 : 0)
                .frame(minHeight: 48)
                .foregroundStyle(isFocused ? TVFullUISurface.focusForeground : Color.white.opacity(0.88))
                .background {
                    Capsule()
                        .fill(isFocused ? TVFullUISurface.focusFill : Color.white.opacity(0.10))
                        .shadow(color: isFocused ? TVFullUISurface.focusShadow : .clear, radius: 12, y: 6)
                }
                .contentShape(Capsule())
                .scaleEffect(isFocused && !reduceMotion ? 1.04 : 1)
                .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
                .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
        }
    }
}

private struct TVHomeRoomRail: View {
    let rail: TVHomeRailData
    let cardWidth: CGFloat
    let appViewModel: AppState
    let onSeeAll: (PluginHomeCategoryRoute) -> Void
    let playback: TVHomePlaybackCoordinator

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var liveViewModel: LiveViewModel

    init(
        rail: TVHomeRailData,
        cardWidth: CGFloat,
        appViewModel: AppState,
        onSeeAll: @escaping (PluginHomeCategoryRoute) -> Void,
        playback: TVHomePlaybackCoordinator
    ) {
        self.rail = rail
        self.cardWidth = cardWidth
        self.appViewModel = appViewModel
        self.onSeeAll = onSeeAll
        self.playback = playback

        let roomListType: LiveRoomListType = rail.playbackMode == .favorite ? .favorite : .live
        let viewModel = LiveViewModel(
            roomListType: roomListType,
            liveType: rail.items.first?.room.liveType ?? .placeholder,
            appViewModel: appViewModel,
            shouldLoadData: false
        )
        viewModel.roomList = rail.rooms
        _liveViewModel = State(initialValue: viewModel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .firstTextBaseline, spacing: 22) {
                Text(rail.title)
                    .font(dynamicTypeSize.isAccessibilitySize ? .title3.bold() : TVFullUIType.sectionTitle)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)

                if let subtitle = rail.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(dynamicTypeSize.isAccessibilitySize ? .body.weight(.medium) : TVFullUIType.cardMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if let route = rail.route {
                    Button {
                        onSeeAll(route)
                    } label: {
                        HStack(spacing: 6) {
                            Text("查看全部")
                            Image(systemName: "chevron.right")
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(TVHomeSeeAllButtonStyle())
                    .focusEffectDisabled()
                    .fixedSize()
                    .accessibilityLabel("查看全部，\(route.title)")
                }
            }
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: TVFullUILayout.gridCardSpacing) {
                    ForEach(rail.items) { item in
                        let card = TVHomePlaybackCoordinator.Card.rail(rail.id, item.id)
                        LiveCardView(
                            index: item.index,
                            currentLiveModel: item.room,
                            onToast: playback.show,
                            cardWidth: cardWidth,
                            coverHeight: TVFullUILayout.roomCoverHeight(for: cardWidth),
                            homeSelection: {
                                playback.open(room: item.room, rooms: rail.rooms, mode: rail.playbackMode, card: card)
                            },
                            onCoverPresentationChange: playback.cardCoverChanged,
                            showsPlatformBadge: rail.subtitle?.isEmpty ?? true,
                            isCheckingHomeRoom: playback.validatingCard == card,
                            cancelHomeCheck: { playback.cancelValidation(for: card) }
                        )
                        .environment(liveViewModel)
                        .environment(appViewModel)
                        .frame(width: cardWidth)
                        .frame(minHeight: TVFullUILayout.roomCardHeight(for: cardWidth), alignment: .top)
                    }
                }
                .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            }
            .scrollClipDisabled()
        }
        .focusSection()
        .onChange(of: rail.rooms) { _, rooms in
            liveViewModel.roomList = rooms
        }
    }
}

private struct TVHomeHeroLoadingContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(0.16))
                .frame(width: 640, height: 64)
            RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(0.10))
                .frame(width: 420, height: 34)
            Capsule()
                .fill(.white.opacity(0.16))
                .frame(width: 228, height: TVFullUILayout.defaultControlHeight)
        }
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.bottom, TVHomeMetrics.heroContentBottomInset)
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("首页内容加载中")
    }
}

private struct TVHomeEmptyHeroContent: View {
    let isRefreshing: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            Text("首页内容暂不可用")
                .font(.largeTitle.weight(.bold))
            Text("内容由已安装插件提供，你仍可从收藏或平台页面继续浏览。")
                .font(.title3)
                .foregroundStyle(.secondary)
                .tvReadableCopy()
            Button(action: retry) {
                if isRefreshing {
                    ProgressView()
                        .frame(minWidth: 180, minHeight: TVFullUILayout.defaultControlHeight)
                } else {
                    Label("重新加载", systemImage: "arrow.clockwise")
                        .frame(minWidth: 180, minHeight: TVFullUILayout.defaultControlHeight)
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(isRefreshing)
            Spacer()
        }
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
    }
}

private struct TVHomeFailureCard: View {
    let pluginNames: [String]
    let isRefreshing: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text("部分内容加载失败")
                    .font(.headline)
                Text(pluginNames.joined(separator: "、"))
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("重试", action: retry)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .disabled(isRefreshing)
        }
        .padding(28)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

private struct TVHomeCategoryView: View {
    let route: PluginHomeCategoryRoute
    private let appViewModel: AppState
    private let playback: TVHomePlaybackCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var model: PluginHomeCategoryModel
    @State private var liveViewModel: LiveViewModel
    @State private var retryGeneration = 0
    @FocusState private var retryFocused: Bool

    init(route: PluginHomeCategoryRoute, appViewModel: AppState, playback: TVHomePlaybackCoordinator) {
        self.route = route
        self.appViewModel = appViewModel
        self.playback = playback
        _model = State(initialValue: PluginHomeCategoryModel(route: route))
        _liveViewModel = State(
            initialValue: LiveViewModel(
                roomListType: .live,
                liveType: route.liveType,
                appViewModel: appViewModel,
                shouldLoadData: false
            )
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let contentWidth = geometry.size.width - 2 * TVFullUILayout.horizontalSafeArea
            categoryContent(cardWidth: TVFullUILayout.roomCardWidth(in: contentWidth))
        }
        .ignoresSafeArea(.container, edges: TVHomeMetrics.ignoredEdges)
        .background { TVFullUICanvasBackground() }
        .toolbar(.hidden, for: .navigationBar)
        .tvFullUIBackCommand(enabled: playback.acceptsInput, perform: goBack)
        .task(id: retryGeneration) {
            if model.rooms.isEmpty {
                await model.load(refresh: true)
                guard !Task.isCancelled else { return }
                retryFocused = model.rooms.isEmpty
            } else if model.errorMessage != nil {
                await model.loadMore()
            }
        }
        .onChange(of: model.rooms) { _, rooms in
            liveViewModel.roomList = rooms
        }
    }

    private func categoryContent(cardWidth: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                Text(route.title)
                    .font(TVFullUIType.pageTitle)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)

                if model.rooms.isEmpty {
                    emptyCategory
                } else {
                    roomGrid(cardWidth: cardWidth)
                    if model.isLoading {
                        ProgressView("正在加载更多内容")
                            .frame(maxWidth: .infinity)
                    } else if model.errorMessage != nil {
                        Button("重试加载更多") { retryGeneration &+= 1 }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .padding(.top, TVHomeMetrics.topInset)
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
        }
        .scrollClipDisabled()
    }

    private var emptyCategory: some View {
        // 返回始终可聚焦，重试期间也保留退出路径。
        let waitingForRooms = model.isLoading || (model.hasMore && model.errorMessage == nil)
        return VStack(spacing: 28) {
            if waitingForRooms {
                ProgressView("正在加载分类")
            } else {
                Text(model.errorMessage ?? "该分类暂无内容")
                    .font(.title3)
                    .lineLimit(4)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: TVFullUILayout.maxReadableMeasure)
            }
            HStack(spacing: 28) {
                if !waitingForRooms {
                    Button("重试") { retryGeneration &+= 1 }
                        .buttonStyle(.borderedProminent)
                        .focused($retryFocused)
                }
                Button("返回", action: goBack)
                    .buttonStyle(.bordered)
                    .accessibilityHint("返回推荐首页")
            }
            .focusSection()
        }
        .frame(maxWidth: .infinity, minHeight: 440)
    }

    private func roomGrid(cardWidth: CGFloat) -> some View {
        let spacing = TVFullUILayout.gridCardSpacing
        let columns = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: TVFullUILayout.gridColumns)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
            ForEach(model.rooms.tvIndexedRooms, id: \.element.id) { index, room in
                let card = TVHomePlaybackCoordinator.Card.category(route, room)
                LiveCardView(
                    index: index,
                    currentLiveModel: room,
                    onToast: playback.show,
                    cardWidth: cardWidth,
                    coverHeight: TVFullUILayout.roomCoverHeight(for: cardWidth),
                    homeSelection: { playback.open(room: room, rooms: model.rooms, mode: .direct, card: card) },
                    onCoverPresentationChange: playback.cardCoverChanged,
                    isCheckingHomeRoom: playback.validatingCard == card,
                    cancelHomeCheck: { playback.cancelValidation(for: card) }
                )
                .environment(liveViewModel)
                .environment(appViewModel)
                .frame(width: cardWidth)
                .frame(minHeight: TVFullUILayout.roomCardHeight(for: cardWidth), alignment: .top)
                .task {
                    if index >= model.rooms.count - TVFullUILayout.gridColumns, model.errorMessage == nil {
                        await model.loadMore()
                    }
                }
            }
        }
        .focusSection()
    }

    private func goBack() {
        guard playback.acceptsInput else { return }
        playback.cancelValidation()
        dismiss()
    }
}

@MainActor
@Observable
private final class TVHomePlaybackCoordinator {
    /// 同一房间可以同时出现在收藏行、推荐行和分类页。只有发起核验的卡片显示进度并拥有取消权。
    enum Card: Equatable {
        case rail(String, String)
        case category(PluginHomeCategoryRoute, LiveModel)
    }

    enum Destination {
        case live(RoomInfoViewModel)
        case shortDrama(LiveModel)
        case vod(LiveModel)
    }

    private let appViewModel: AppState

    private(set) var destination: Destination?
    var generalSettings: GeneralSettingModel { appViewModel.generalSettingsViewModel }
    var isPresented = false
    var showToast = false
    var toastTitle = ""
    var toastSymbol = "checkmark.circle.fill"
    private var isPresentingCardCover = false
    private(set) var validatingCard: Card?
    @ObservationIgnored private var validationTask: Task<Void, Never>?

    init(appViewModel: AppState) {
        self.appViewModel = appViewModel
    }

    // 播放器的内容保留到 onDismiss，退场过程中也不把遥控器按键交给首页。
    var acceptsInput: Bool {
        appViewModel.selection == 4 && appViewModel.pluginAvailability.hasAvailablePlugins
            && !appViewModel.showPluginManagement && !appViewModel.pluginSourceSyncService.isInstalling
            && !appViewModel.showDeepLinkPlayer && !isPresentingCardCover
            && !isPresented && destination == nil
    }

    func cardCoverChanged(_ presented: Bool) {
        if presented { cancelValidation() }
        isPresentingCardCover = presented
    }

    func playerDismissed() {
        destination = nil
    }

    func cancelValidation(for card: Card? = nil) {
        if let card, validatingCard != card { return }
        validationTask?.cancel()
        validationTask = nil
        validatingCard = nil
    }

    func open(room: LiveModel, rooms: [LiveModel], mode: TVHomePlaybackMode, card: Card? = nil) {
        guard acceptsInput else { return }
        if let card, validatingCard == card { return }
        cancelValidation()
        if TVVodRoute.matches(room: room, appViewModel: appViewModel) {
            present(.vod(room))
            return
        }
        if TVShortDramaRoute.matches(room: room, appViewModel: appViewModel) {
            present(.shortDrama(room))
            return
        }
        if PlatformHostBehavior.isPlayableRoom(room) {
            openLive(room: room, rooms: rooms, mode: mode)
            return
        }
        guard PlatformCapability.supports(.liveState, for: room.liveType) else {
            // 推荐协议的状态字段可选。来源也未提供状态查询时，保留未知状态房间的直接播放入口。
            let state = room.liveState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if mode == .direct, state.isEmpty || state == LiveState.unknow.rawValue {
                openLive(room: room, rooms: rooms, mode: mode)
            } else {
                show(success: false, title: "该房间暂不可播放")
            }
            return
        }

        validatingCard = card
        validationTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self?.validationTask = nil
                    self?.validatingCard = nil
                }
            }
            do {
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId,
                    userId: room.userId,
                    liveType: room.liveType
                )
                guard !Task.isCancelled, let self, acceptsInput else { return }
                var updatedRoom = room
                updatedRoom.liveState = state.rawValue
                guard PlatformHostBehavior.isPlayableRoom(updatedRoom) else {
                    show(success: false, title: state == .close ? "主播已经下播" : "该房间暂不可播放")
                    return
                }
                var updatedRooms = rooms
                for index in rooms.indices where rooms[index] == room && rooms[index].userId == room.userId {
                    updatedRooms[index].liveState = state.rawValue
                }
                openLive(room: updatedRoom, rooms: updatedRooms, mode: mode)
            } catch {
                guard !Task.isCancelled, let self, acceptsInput else { return }
                show(success: false, title: "状态获取失败，请稍后再试")
            }
        }
    }

    private func openLive(room: LiveModel, rooms: [LiveModel], mode: TVHomePlaybackMode) {
        appViewModel.historyViewModel.addHistory(room: room)
        let roomType: LiveRoomListType = mode == .favorite ? .favorite : .live
        let infoModel = RoomInfoViewModel(
            currentRoom: room,
            appViewModel: appViewModel,
            enterFromLive: mode == .direct,
            roomType: roomType
        )
        infoModel.roomList = rooms
        present(.live(infoModel))
    }

    private func present(_ destination: Destination) {
        self.destination = destination
        isPresented = true
    }

    func show(success: Bool, title: String) {
        toastSymbol = success ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        toastTitle = title
        showToast = true
    }

    func showRefreshing() {
        toastSymbol = "arrow.clockwise"
        toastTitle = "正在刷新推荐"
        showToast = true
    }
}

private struct TVHomePlaybackPresentationModifier: ViewModifier {
    let coordinator: TVHomePlaybackCoordinator

    func body(content: Content) -> some View {
        @Bindable var coordinator = coordinator

        content
            .fullScreenCover(isPresented: $coordinator.isPresented, onDismiss: coordinator.playerDismissed) {
                switch coordinator.destination {
                case .vod(let room):
                    TVVodContainerView(room: room, settings: coordinator.generalSettings) {
                        coordinator.isPresented = false
                    }
                    .id(room.id)
                case .shortDrama(let room):
                    TVShortDramaPlayerView(room: room) {
                        coordinator.isPresented = false
                    }
                    .id(room.id)
                case .live(let roomInfoViewModel):
                    DetailPlayerView { isPresented, _ in
                        coordinator.isPresented = isPresented
                    }
                    .environment(roomInfoViewModel)
                    .environment(roomInfoViewModel.appViewModel)
                    .ignoresSafeArea()
                case nil:
                    EmptyView()
                }
            }
            .tvRoomToast(
                isPresented: $coordinator.showToast,
                symbol: coordinator.toastSymbol,
                title: coordinator.toastTitle
            )
    }
}

extension View {
    @MainActor
    func tvRoomCardFeedback(_ model: LiveViewModel) -> some View {
        @Bindable var liveModel = model
        return tvRoomToast(
            isPresented: $liveModel.showToast,
            symbol: model.toastTypeIsSuccess ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
            title: model.toastTitle
        )
    }

    fileprivate func tvRoomToast(isPresented: Binding<Bool>, symbol: String, title: String) -> some View {
        simpleToast(
            isPresented: isPresented,
            options: SimpleToastOptions(alignment: .top, hideAfter: 1.8)
        ) {
            Label(title, systemImage: symbol)
                .font(TVFullUIType.cardMeta)
                .padding(20)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(.white)
                .allowsHitTesting(false)
        }
    }

    fileprivate func tvHomePlaybackPresentation(_ coordinator: TVHomePlaybackCoordinator) -> some View {
        modifier(TVHomePlaybackPresentationModifier(coordinator: coordinator))
    }
}

private enum TVHomeMetrics {
    // 侧栏折叠后仍占据左上角。旧系统保留原生顶栏提供的安全区。
    static var ignoredEdges: Edge.Set {
        if #available(tvOS 18.0, *) { return .all }
        return [.horizontal, .bottom]
    }

    static var topInset: CGFloat {
        if #available(tvOS 18.0, *) { return TVFullUILayout.rootContentTopInset }
        return 0
    }

    static let heroContentBottomInset: CGFloat = 96
    static let bannerFocusProxyWidth: CGFloat = 72
    static let bannerFocusProxyHeight: CGFloat = TVFullUILayout.defaultControlHeight
    static let autoplayInterval: TimeInterval = 6
}

private enum TVHomePlaybackMode: Equatable {
    case direct
    case favorite
}

private struct TVHomeRailData: Identifiable {
    struct Item: Identifiable {
        let id: String
        let index: Int
        let room: LiveModel
    }

    let id: String
    let title: String
    let subtitle: String?
    let items: [Item]
    var rooms: [LiveModel] { items.map(\.room) }
    let route: PluginHomeCategoryRoute?
    let playbackMode: TVHomePlaybackMode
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
    let urls: [URL]
    let processor: TVHomeArtworkProcessor?
}
