//
//  MacHomeView.swift
//  AngelLiveMacOS
//
//  插件驱动的 macOS 首页。内容层次沿用 iPad：首页焦点、收藏和插件推荐分区。
//

import AngelLiveCore
import AngelLiveDependencies
import Combine
import SwiftUI

struct MacPageRefreshAction: Equatable {
    let id: AnyHashable
    let perform: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    @MainActor
    func callAsFunction() {
        perform()
    }
}

private struct MacPageRefreshFocusedKey: FocusedValueKey {
    typealias Value = MacPageRefreshAction
}

extension FocusedValues {
    var macPageRefreshAction: MacPageRefreshAction? {
        get { self[MacPageRefreshFocusedKey.self] }
        set { self[MacPageRefreshFocusedKey.self] = newValue }
    }
}

struct MacPageRefreshRegistration: ViewModifier {
    let isSelected: Bool
    let action: MacPageRefreshAction

    @ViewBuilder
    func body(content: Content) -> some View {
        if isSelected {
            content.focusedSceneValue(\.macPageRefreshAction, action)
        } else {
            content
        }
    }
}

struct MacHomeView: View {
    let isSelected: Bool
    let window: NSWindow?
    let onShowFavorites: () -> Void

    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(ToastManager.self) private var toastManager
    @Environment(\.openWindow) private var openWindow

    @State private var model = PluginHomeFeedModel()
    @State private var refreshCoordinator = ManualRefreshCoordinator()
    @State private var credentialRevision = 0
    @State private var windowIsKeyAndVisible = false

    private var isManualRefreshing: Bool {
        refreshCoordinator.isRefreshing || model.isRefreshing
    }

    var body: some View {
        GeometryReader { geometry in
            let contentWidth = min(max(geometry.size.width - 48, 320), 1_440)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 36) {
                    hero(contentWidth: contentWidth)

                    if !favoriteModel.liveRoomList.isEmpty {
                        MacHomeRoomRail(
                            title: "我的收藏",
                            subtitle: favoriteModel.isFavoriteStatusRefreshing ? "状态更新中" : nil,
                            rooms: Array(favoriteModel.liveRoomList.prefix(10)),
                            trailingTitle: "全部",
                            trailingAction: onShowFavorites,
                            openMode: .favorite
                        )
                    }

                    ForEach(model.sectionEntries) { entry in
                        MacHomePluginSection(entry: entry)
                    }

                    if isAwaitingFirstContent {
                        MacHomeLoadingSections(posterSources: model.platformOptions.filter {
                            model.selectedPluginId == nil || $0.pluginId == model.selectedPluginId
                        }.prefix(2).map { PlatformHostBehavior.isOnDemand($0.liveType) })
                            .shimmering()
                    }

                    if model.hasLoaded,
                       model.bannerEntries.isEmpty,
                       model.sectionEntries.isEmpty,
                       favoriteModel.liveRoomList.isEmpty {
                        ErrorView.empty(
                            title: "暂无首页推荐",
                            message: "已安装的内容源暂未返回推荐内容，请稍后刷新。",
                            symbolName: "rectangle.stack",
                            tint: .secondary,
                            showsBackground: false
                        )
                        .frame(
                            minHeight: model.failedPluginNames.isEmpty
                                ? max(320, geometry.size.height - 88)
                                : 320
                        )
                    }

                    if !model.failedPluginNames.isEmpty {
                        MacHomeFailureCard(
                            pluginNames: model.failedPluginNames,
                            isRefreshing: isManualRefreshing,
                            retry: refreshHome
                        )
                    }
                }
                .frame(width: contentWidth, alignment: .leading)
                .padding(.vertical, 24)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                await performManualRefresh()
            }
            .background(AppConstants.Colors.primaryBackground)
        }
        .navigationTitle("首页")
        .toolbar {
            ToolbarItem {
                Button(action: refreshAll) {
                    Image(systemName: "arrow.trianglehead.2.counterclockwise")
                }
                .accessibilityLabel("刷新首页")
                .help("刷新首页")
                .disabled(isManualRefreshing)
            }
        }
        .navigationDestination(for: PluginHomeCategoryRoute.self) { route in
            MacHomeCategoryView(route: route)
                .apiCredentialContentIdentity(pluginId: route.pluginId)
        }
        .modifier(
            MacPageRefreshRegistration(
                isSelected: isSelected,
                action: MacPageRefreshAction(id: ObjectIdentifier(model), perform: refreshAll)
            )
        )
        .onChange(of: window, initial: true) { updateWindowActivity() }
        .onReceive(Publishers.Merge3(
            NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: window),
            NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: window),
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
        )) { _ in updateWindowActivity() }
        .task(id: MacHomeRefreshTrigger(
            installedPluginIds: pluginAvailability.installedPluginIds,
            availabilityConfirmed: pluginAvailability.hasCheckedAvailability,
            catalogRevision: pluginAvailability.catalogRevision,
            credentialRevision: credentialRevision
        )) {
            let installedPluginIds = pluginAvailability.installedPluginIds
            let availabilityConfirmed = pluginAvailability.hasCheckedAvailability
            model.selectPlatform(pluginId: nil)
            let context = await PluginHomeFeedRefreshContext.current(for: installedPluginIds)
            guard !Task.isCancelled else { return }
            await model.refresh(
                installedPluginIds: installedPluginIds,
                availabilityConfirmed: availabilityConfirmed,
                context: context
            )
            await refreshFavoritesIfNeeded()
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
    }

    @ViewBuilder
    private func hero(contentWidth: CGFloat) -> some View {
        let heroWidth = MacHomeHeroMetrics.width(for: contentWidth)
        let heroHeight = MacHomeHeroMetrics.height(for: heroWidth)

        if !model.bannerEntries.isEmpty {
            MacHomeHeroCarousel(entries: model.bannerEntries, width: heroWidth,
                                allowsAutoplay: isSelected && windowIsKeyAndVisible && !fullscreenPlayerManager.showFullscreenPlayer)
                .frame(width: contentWidth, alignment: .center)
        } else if isAwaitingFirstContent {
            RoundedRectangle(
                cornerRadius: MacHomeHeroMetrics.cornerRadius,
                style: .continuous
            )
                .fill(Color.gray.opacity(0.24))
                .frame(width: heroWidth, height: heroHeight)
                .frame(width: contentWidth, alignment: .center)
                .shimmering()
        }
    }

    private func updateWindowActivity() {
        windowIsKeyAndVisible = window?.isKeyWindow == true && window?.occlusionState.contains(.visible) == true
    }

    private var isAwaitingFirstContent: Bool {
        let hasConfiguredSources = !pluginAvailability.installedPluginIds.isEmpty
        return model.bannerEntries.isEmpty
            && model.sectionEntries.isEmpty
            && (
                !pluginAvailability.hasCheckedAvailability
                    || pluginAvailability.isChecking
                    || (hasConfiguredSources && !model.hasRestoredCache)
                    || (hasConfiguredSources && !model.hasLoaded)
            )
    }

    @MainActor
    private func refreshFavoritesIfNeeded() async {
        // 首页切回不再顺带全量刷新收藏；仅在冷启动尚未完成首次收藏加载时按刷新策略触发。
        guard favoriteModel.lastFavoriteRefreshTime == nil else { return }
        if favoriteModel.shouldSync(reason: .coldStart) {
            await favoriteModel.syncWithActor(reason: .coldStart)
        }
    }

    private func refreshHome() {
        refreshCoordinator.trigger {
            await executeHomeFeedRefresh(includeFavorites: false)
        }
    }

    private func refreshAll() {
        refreshCoordinator.trigger {
            await executeHomeFeedRefresh(includeFavorites: true)
        }
    }

    @MainActor
    private func performManualRefresh() async {
        await refreshCoordinator.refresh {
            await executeHomeFeedRefresh(includeFavorites: true)
        }
    }

    @MainActor
    private func executeHomeFeedRefresh(includeFavorites: Bool) async {
        let installedPluginIds = pluginAvailability.installedPluginIds
        let context = await PluginHomeFeedRefreshContext.current(for: installedPluginIds)
        guard !Task.isCancelled else { return }
        await model.refresh(
            installedPluginIds: installedPluginIds,
            availabilityConfirmed: pluginAvailability.hasCheckedAvailability,
            context: context,
            force: true,
            scopedToSelectedPlugin: true
        )
        if includeFavorites, model.selectedPluginId == nil {
            await favoriteModel.pullToRefresh()
        }
    }
}

private struct MacHomeRefreshTrigger: Hashable {
    let installedPluginIds: [String]
    let availabilityConfirmed: Bool
    let catalogRevision: UInt
    let credentialRevision: Int
}

private struct MacHomeLoadingSections: View {
    let posterSources: [Bool]

    var body: some View {
        ForEach(0..<(posterSources == [true] ? 1 : 2), id: \.self) { index in
            VStack(alignment: .leading, spacing: 14) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.gray.opacity(0.28))
                    .frame(width: 150, height: 22)
                if posterSources.indices.contains(index) && posterSources[index] {
                    MacPosterGrid(padded: false) {
                        ForEach(0..<6, id: \.self) { _ in MacPosterSkeleton() }
                    }
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: 196, maximum: 248), spacing: 12)
                        ],
                        alignment: .leading,
                        spacing: 18
                    ) {
                        ForEach(0..<4, id: \.self) { _ in
                            LiveRoomCardSkeleton()
                        }
                    }
                }
            }
        }
    }
}

private struct MacHomeFailureCard: View {
    let pluginNames: [String]
    let isRefreshing: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("部分推荐加载失败")
                    .font(.headline)
                Text(pluginNames.joined(separator: "、"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("重试", action: retry)
                .disabled(isRefreshing)
        }
        .padding(16)
        .background(AppConstants.Colors.secondaryBackground, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct MacHomeCategoryView: View {
    let route: PluginHomeCategoryRoute
    @State private var model: PluginHomeCategoryModel
    @State private var refreshCoordinator = ManualRefreshCoordinator()
    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(\.openWindow) private var openWindow

    init(route: PluginHomeCategoryRoute) {
        self.route = route
        _model = State(initialValue: PluginHomeCategoryModel(route: route))
    }

    private var isManualRefreshing: Bool {
        refreshCoordinator.isRefreshing || model.isLoading
    }

    var body: some View {
        let profile = route.presentation
        let posters = profile.kind.usesPosterPresentation
        Group {
            if model.rooms.isEmpty, model.isLoading {
                ScrollView {
                    if posters {
                        MacPosterGrid {
                            ForEach(0..<12, id: \.self) { _ in MacPosterSkeleton() }
                        }
                    } else {
                        LiveRoomSkeletonGrid().padding(.vertical, 20)
                    }
                }
                .shimmering()
            } else if model.rooms.isEmpty, let error = model.errorMessage {
                ErrorView(
                    title: "加载失败",
                    message: error,
                    showRetry: true,
                    onRetry: triggerManualRefresh
                )
            } else if model.rooms.isEmpty {
                ErrorView.empty(
                    title: posters ? profile.emptyTitle : "暂无直播",
                    message: posters ? profile.emptyMessage : "当前推荐分类下没有正在直播的房间。",
                    symbolName: posters ? profile.emptySymbolName : "video.slash",
                    tint: .secondary, layout: .compact(minHeight: 0)
                )
            } else {
                ScrollView {
                    if posters {
                        MacPosterGrid {
                            ForEach(model.rooms) { room in
                                LiveRoomCardButton(room: room) { MacPosterCard(room: room) }
                                    .onAppear {
                                        if room.id == model.rooms.last?.id { Task { await model.loadMore() } }
                                    }
                            }
                        }
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 16)],
                            spacing: 20
                        ) {
                            ForEach(model.rooms) { room in
                                Button {
                                    fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
                                } label: {
                                    LiveRoomCard(room: room)
                                }
                                .buttonStyle(MacRoomCardButtonStyle())
                                .macRoomCardHoverEffect()
                                .onAppear {
                                    if room.id == model.rooms.last?.id {
                                        Task { await model.loadMore() }
                                    }
                                }
                            }
                        }
                        .padding(24)
                    }

                    if model.isLoading && !refreshCoordinator.isRefreshing {
                        ProgressView()
                            .padding(.bottom, 24)
                    }
                }
                .scrollBounceBehavior(.always, axes: .vertical)
                .refreshable {
                    await performManualRefresh()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppConstants.Colors.primaryBackground)
        .navigationTitle(route.title)
        .toolbar {
            ToolbarItem {
                Button(action: triggerManualRefresh) {
                    Image(systemName: "arrow.trianglehead.2.counterclockwise")
                }
                .accessibilityLabel("刷新")
                .help("刷新 (⌘R)")
                .disabled(isManualRefreshing)
            }
        }
        .focusedSceneValue(
            \.macPageRefreshAction,
            MacPageRefreshAction(id: ObjectIdentifier(model), perform: triggerManualRefresh)
        )
        .task {
            if model.rooms.isEmpty {
                await model.load(refresh: true)
            }
        }
    }

    private func triggerManualRefresh() {
        refreshCoordinator.trigger {
            await model.load(refresh: true)
        }
    }

    @MainActor
    private func performManualRefresh() async {
        await refreshCoordinator.refresh {
            await model.load(refresh: true)
        }
    }
}
