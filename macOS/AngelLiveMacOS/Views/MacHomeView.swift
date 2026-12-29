//
//  MacHomeView.swift
//  AngelLiveMacOS
//
//  插件驱动的 macOS 首页。内容层次沿用 iPad：首页焦点、收藏和插件推荐分区。
//

import AngelLiveCore
import AngelLiveDependencies
import Combine
import Kingfisher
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

private enum MacHomeHeroMetrics {
    static let maximumWidth: CGFloat = 1_080
    static let sidePanelMinimumWidth: CGFloat = 760
    static let cornerRadius = AppConstants.CornerRadius.lg

    static func width(for contentWidth: CGFloat) -> CGFloat {
        let availableWidth = max(contentWidth, 320)
        guard availableWidth >= sidePanelMinimumWidth else { return availableWidth }

        // 宽窗口保留足够两侧留白，避免为了填满窗口继续放大低分辨率图片。
        let proportionalWidth = availableWidth * 0.78
        return min(max(proportionalWidth, sidePanelMinimumWidth), maximumWidth)
    }

    static func height(for width: CGFloat) -> CGFloat {
        if width >= sidePanelMinimumWidth {
            // 聚焦推荐位：16:9 媒体 + 右侧信息面板，整体约 2.5:1。
            return width / 2.5
        }
        return width * 9 / 16
    }
}

private enum MacHomeRoomOpenMode: Equatable {
    case direct
    case favorite
}

private struct MacHomePluginSection: View {
    let entry: HomeSectionEntry

    private var subtitle: String {
        let source = entry.section.personalized
            ? "为你推荐 · 来自 \(entry.pluginDisplayName)"
            : "来自 \(entry.pluginDisplayName)"
        guard let text = entry.section.subtitle, !text.isEmpty else { return source }
        return "\(text) · \(source)"
    }

    private var route: PluginHomeCategoryRoute? {
        entry.section.seeAllTarget.map {
            PluginHomeCategoryRoute(
                pluginId: entry.pluginId,
                liveType: entry.liveType,
                category: $0,
                fallbackTitle: entry.section.title
            )
        }
    }

    var body: some View {
        MacHomeRoomRail(
            title: entry.section.title,
            subtitle: subtitle,
            rooms: entry.section.items.map(\.room),
            route: route,
            openMode: .direct, usesPosters: entry.usesPosters
        )
    }
}

private struct MacHomeRoomRail: View {
    let title: String
    let subtitle: String?
    let rooms: [LiveModel]
    var trailingTitle: String?
    var trailingAction: (() -> Void)?
    var route: PluginHomeCategoryRoute?
    let openMode: MacHomeRoomOpenMode
    var usesPosters = false

    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(ToastManager.self) private var toastManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                if let route {
                    NavigationLink(value: route) {
                        MacHomeSeeAllLabel()
                    }
                    .buttonStyle(.borderless)
                } else if let trailingTitle, let trailingAction {
                    Button(action: trailingAction) {
                        MacHomeSeeAllLabel(title: trailingTitle)
                    }
                    .buttonStyle(.borderless)
                } else if !rooms.isEmpty {
                    NavigationLink {
                        MacHomeAllRoomsView(
                            title: title,
                            rooms: rooms,
                            openMode: openMode, usesPosters: usesPosters
                        )
                    } label: {
                        MacHomeSeeAllLabel()
                    }
                    .buttonStyle(.borderless)
                }
            }

            if usesPosters {
                MacPosterGrid(padded: false) {
                    ForEach(rooms) { room in
                        LiveRoomCardButton(room: room) { MacPosterCard(room: room) }
                    }
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 196, maximum: 248), spacing: 12)
                    ],
                    alignment: .leading,
                    spacing: 18
                ) {
                    ForEach(rooms) { room in
                        MacHomeRoomTile(room: room) {
                            open(room)
                        }
                    }
                }
            }
        }
    }

    private func open(_ room: LiveModel) {
        if openMode == .favorite, room.liveState == LiveState.close.rawValue,
           !MacRoomPlaybackRouting.isOnDemand(room) {
            toastManager.show(icon: "tv.slash", message: "主播已下播")
        } else {
            fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
        }
    }
}

private struct MacHomeSeeAllLabel: View {
    var title = "全部"

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
    }
}

private struct MacHomeRoomTile: View {
    let room: LiveModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LiveRoomCard(room: room)
                .frame(maxWidth: .infinity)
                .padding(7)
        }
        .buttonStyle(MacRoomCardButtonStyle())
        .macRoomCardHoverEffect()
        .modifier(MacHomeRoomAccessibility(room: room))
    }
}

private struct MacHomeRoomAccessibility: ViewModifier {
    let room: LiveModel

    func body(content: Content) -> some View {
        content
            .accessibilityLabel("\(room.macDisplayTitle)，\(room.userName)")
            .accessibilityHint("打开直播间")
    }
}

private struct MacHomeHeroCarousel: View {
    let entries: [HomeBannerEntry]
    let width: CGFloat
    let allowsAutoplay: Bool

    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedID: String?
    @State private var autoplayProgress: CGFloat = 1

    private let autoplayInterval: TimeInterval = 6
    private var height: CGFloat { MacHomeHeroMetrics.height(for: width) }
    private var indicatorRegionWidth: CGFloat {
        width >= MacHomeHeroMetrics.sidePanelMinimumWidth ? height * 16 / 9 : width
    }

    private var activeEntry: HomeBannerEntry? {
        entries.first(where: { $0.id == selectedID }) ?? entries.first
    }

    private var activeID: String? {
        activeEntry?.id
    }

    var body: some View {
        ZStack {
            if let activeEntry {
                destination(for: activeEntry)
                    .id(activeEntry.id)
                    .transition(reduceMotion ? .identity : .opacity)
            }

            if entries.count > 1 {
                HStack {
                    carouselButton("上一张推荐", systemImage: "chevron.left", action: showPrevious)
                    Spacer()
                    carouselButton("下一张推荐", systemImage: "chevron.right", action: showNext)
                }
                .padding(.horizontal, 14)
                .frame(width: indicatorRegionWidth)
                .frame(maxWidth: .infinity, alignment: .leading)

                MacHomeHeroPageIndicator(
                    entries: entries,
                    selectedID: activeID,
                    progress: canAutoplay ? autoplayProgress : 1
                )
                .id(canAutoplay)
                .padding(.trailing, 22)
                .padding(.bottom, 18)
                .frame(width: indicatorRegionWidth, height: height, alignment: .bottomTrailing)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: activeID)
        .onAppear(perform: normalizeSelection)
        .onChange(of: entries.map(\.id)) { _, _ in normalizeSelection() }
        .task(id: autoplayTaskID) {
            await runAutoplayIfNeeded()
        }
    }

    private var autoplayTaskID: String {
        "\(entries.map(\.id).joined(separator: "|"))::\(selectedID ?? "")::\(canAutoplay)"
    }

    private var canAutoplay: Bool {
        allowsAutoplay && entries.count > 1 && scenePhase == .active && !reduceMotion
    }

    @MainActor
    private func runAutoplayIfNeeded() async {
        var resetTransaction = Transaction()
        resetTransaction.disablesAnimations = true
        withTransaction(resetTransaction) {
            autoplayProgress = canAutoplay ? 0 : 1
        }

        guard canAutoplay else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        withAnimation(.linear(duration: autoplayInterval)) {
            autoplayProgress = 1
        }

        do {
            try await Task.sleep(for: .seconds(autoplayInterval))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        showNext()
    }

    private func carouselButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.bold())
                .frame(width: 34, height: 34)
                .background(.ultraThinMaterial, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }

    @ViewBuilder
    private func destination(for entry: HomeBannerEntry) -> some View {
        switch entry.banner.target {
        case .room(let room):
            Button {
                fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
            } label: {
                MacHomeHeroCard(entry: entry, width: width, height: height)
            }
            .buttonStyle(.plain)
        case .category(let category):
            NavigationLink(value: PluginHomeCategoryRoute(
                pluginId: entry.pluginId,
                liveType: entry.liveType,
                category: category,
                fallbackTitle: entry.banner.title
            )) {
                MacHomeHeroCard(entry: entry, width: width, height: height)
            }
            .buttonStyle(.plain)
        }
    }

    private func normalizeSelection() {
        guard !entries.isEmpty else {
            selectedID = nil
            return
        }
        if !entries.contains(where: { $0.id == selectedID }) {
            selectedID = entries[0].id
        }
    }

    private func showPrevious() {
        moveSelection(offset: -1)
    }

    private func showNext() {
        moveSelection(offset: 1)
    }

    private func moveSelection(offset: Int) {
        guard !entries.isEmpty else { return }
        let current = entries.firstIndex(where: { $0.id == selectedID }) ?? 0
        let index = (current + offset + entries.count) % entries.count
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
            selectedID = entries[index].id
        }
    }
}

private struct MacHomeHeroPageIndicator: View {
    let entries: [HomeBannerEntry]
    let selectedID: String?
    let progress: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            ForEach(entries) { entry in
                MacHomeHeroPageProgressCapsule(
                    isSelected: entry.id == selectedID,
                    progress: entry.id == selectedID ? progress : 0
                )
            }
        }
        .frame(height: 28)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selectedID)
        .accessibilityHidden(true)
    }
}

private struct MacHomeHeroPageProgressCapsule: View {
    let isSelected: Bool
    let progress: CGFloat

    private let capsuleWidth: CGFloat = 18
    private let capsuleHeight: CGFloat = 5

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
        .fill(AppConstants.Colors.tertiaryText)
        .overlay(alignment: .leading) {
            RoundedRectangle(
                cornerRadius: capsuleHeight / 2,
                style: .continuous
            )
            .fill(AppConstants.Colors.primaryText)
            .frame(width: fillWidth, height: capsuleHeight)
        }
        .frame(
            width: isSelected ? capsuleWidth : capsuleHeight,
            height: capsuleHeight
        )
    }
}

private struct MacHomeHeroCard: View {
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.displayScale) private var displayScale
    let entry: HomeBannerEntry
    let width: CGFloat
    let height: CGFloat

    private var preferredImageURL: URL? {
        // Banner 是插件为首页焦点位专门提供的图，优先级应高于普通房间封面。
        entry.banner.imageURL ?? roomCoverURL
    }

    private var fallbackImageURL: URL? {
        guard preferredImageURL != roomCoverURL else { return nil }
        return roomCoverURL
    }

    private var room: LiveModel? {
        guard case .room(let room) = entry.banner.target else { return nil }
        return room
    }

    private var roomCoverURL: URL? {
        guard let room, !room.roomCover.isEmpty else { return nil }
        return URL(string: room.roomCover)
    }

    private var usesSidePanel: Bool {
        width >= MacHomeHeroMetrics.sidePanelMinimumWidth
    }

    private var mediaWidth: CGFloat {
        usesSidePanel ? height * 16 / 9 : width
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: MacHomeHeroMetrics.cornerRadius,
            style: .continuous
        )
    }

    private var bannerTitle: String? {
        meaningfulText(entry.banner.title)
    }

    private var translatableBannerRoomTitle: String? {
        guard let room, !room.isHostProvided,
              let bannerTitle,
              matchesVisibleText(room.roomTitle, bannerTitle) else {
            return nil
        }
        return room.roomTitle
    }

    @ViewBuilder
    private var bannerTitleView: some View {
        if let roomTitle = translatableBannerRoomTitle {
            TranslatedRoomTitle(roomTitle)
        } else if let bannerTitle {
            Text(bannerTitle)
        }
    }

    private var displayedRoomUserName: String? {
        guard let room, let value = meaningfulText(room.userName) else { return nil }
        guard !matchesVisibleText(value, bannerTitle) else { return nil }
        return value
    }

    private var bannerBadgeText: String? {
        guard let value = meaningfulText(entry.banner.badge) else { return nil }
        guard !matchesVisibleText(value, bannerTitle),
              !matchesVisibleText(value, displayedRoomUserName) else { return nil }
        return value
    }

    private var bannerSubtitle: String? {
        guard let value = meaningfulText(entry.banner.subtitle) else { return nil }
        guard !matchesVisibleText(value, bannerTitle),
              !matchesVisibleText(value, displayedRoomUserName),
              !matchesVisibleText(value, bannerBadgeText) else { return nil }
        return value
    }

    private var actionTitle: String {
        switch entry.banner.target {
        case .room:
            return "立即观看"
        case .category:
            return "查看分类"
        }
    }

    private var actionSymbol: String {
        switch entry.banner.target {
        case .room:
            return "play.fill"
        case .category:
            return "rectangle.grid.2x2.fill"
        }
    }

    var body: some View {
        Group {
            if usesSidePanel {
                sidePanelLayout
            } else {
                compactLayout
            }
        }
        .frame(width: width, height: height)
        .background(AppConstants.Colors.secondaryBackground, in: cardShape)
        .clipShape(cardShape)
        .overlay {
            cardShape
                .strokeBorder(
                    AppConstants.Colors.separator.opacity(0.35),
                    lineWidth: 0.5
                )
        }
        .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 8)
        .contentShape(cardShape)
    }

    private var sidePanelLayout: some View {
        HStack(spacing: 0) {
            heroImage
                .frame(width: mediaWidth, height: height)
                .clipped()

            heroInformationPanel
                .frame(width: width - mediaWidth, height: height)
                .background {
                    ZStack {
                        AppConstants.Colors.secondaryBackground
                        Color.primary.opacity(0.035)
                    }
                }
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(AppConstants.Colors.separator.opacity(0.5))
                        .frame(width: 1)
                }
        }
    }

    private var compactLayout: some View {
        ZStack(alignment: .bottomLeading) {
            heroImage
            .frame(width: width, height: height)

            LinearGradient(
                colors: [.clear, .black.opacity(0.15), .black.opacity(0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: width, height: height)

            VStack(alignment: .leading, spacing: 7) {
                bannerBadge
                if bannerTitle != nil {
                    bannerTitleView
                        .font(.largeTitle.bold())
                        .lineLimit(2)
                }
                if let bannerSubtitle {
                    Text(bannerSubtitle)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(2)
                }
                HStack(spacing: 4) {
                    Text("来自")
                    platformSourceLabel
                }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
            }
            .foregroundStyle(.white)
            .padding(28)
            .padding(.trailing, 80)
            .frame(width: width, height: height, alignment: .bottomLeading)
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private var heroImage: some View {
        MacHomeHeroRemoteImage(
            url: preferredImageURL,
            fallbackURL: fallbackImageURL,
            liveType: entry.liveType,
            targetSize: CGSize(width: mediaWidth, height: height)
        )
    }

    private var heroInformationPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let room, let displayedRoomUserName {
                HStack(alignment: .center, spacing: 10) {
                    RemoteAvatarView(url: URL(string: room.userHeadImg), size: 42, liveType: room.liveType) {
                        Circle()
                            .fill(.quaternary)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .foregroundStyle(.secondary)
                            }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayedRoomUserName)
                            .font(.headline)
                            .lineLimit(1)
                        if let watchedCount = room.liveWatchedCount, !watchedCount.isEmpty {
                            Text("\(watchedCount) 人正在观看")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            bannerBadge

            if bannerTitle != nil {
                bannerTitleView
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let bannerSubtitle {
                Text(bannerSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                platformSourceLabel

                Spacer(minLength: 4)

                Label(actionTitle, systemImage: actionSymbol)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(22)
    }

    @ViewBuilder
    private var bannerBadge: some View {
        if let bannerBadgeText {
            Text(bannerBadgeText)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.18), in: Capsule())
                .foregroundStyle(Color.accentColor)
        }
    }

    private var platformSourceLabel: some View {
        HStack(spacing: 6) {
            if let image = MacPlatformIconProvider.tabImage(
                for: entry.liveType,
                catalogRevision: pluginAvailability.catalogRevision,
                pixelSize: max(1, Int(ceil(16 * displayScale)))
            ) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "puzzlepiece.extension")
            }

            Text(entry.pluginDisplayName)
                .lineLimit(1)
        }
    }

    private func meaningfulText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "-" else { return nil }
        return trimmed
    }

    private func matchesVisibleText(_ value: String, _ other: String?) -> Bool {
        guard let other else { return false }
        return comparisonKey(value) == comparisonKey(other)
    }

    private func comparisonKey(_ value: String) -> String {
        value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current
            )
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
    }
}

private struct MacHomeHeroRemoteImage: View {
    let url: URL?
    let fallbackURL: URL?
    let liveType: LiveType
    let targetSize: CGSize

    @Environment(\.displayScale) private var displayScale

    private var downsamplingSize: CGSize {
        let headroom: CGFloat = 1.1
        return CGSize(
            width: max(targetSize.width, 1) * headroom,
            height: max(targetSize.height, 1) * headroom
        )
    }

    var body: some View {
        if let url {
            KFImage.pluginURL(url, liveType: liveType)
                .loadDiskFileSynchronously(false)
                .backgroundDecode()
                .cancelOnDisappear(true)
                .setProcessor(DownsamplingImageProcessor(size: downsamplingSize))
                .scaleFactor(displayScale)
                .cacheOriginalImage()
                .pluginAlternativeSources(fallbackURL.map { [$0] } ?? [], liveType: liveType)
                .placeholder { placeholder }
                .fade(duration: 0.2)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(AppConstants.Colors.placeholderGradient())
            .overlay {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 58))
                    .foregroundStyle(.secondary)
            }
    }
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

private struct MacHomeAllRoomsView: View {
    let title: String
    let rooms: [LiveModel]
    let openMode: MacHomeRoomOpenMode
    var usesPosters = false

    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(ToastManager.self) private var toastManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            if usesPosters {
                MacPosterGrid(padded: false) {
                    ForEach(rooms) { room in
                        LiveRoomCardButton(room: room) { MacPosterCard(room: room) }
                    }
                }
                .padding(24)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 196, maximum: 248), spacing: 16)
                    ],
                    spacing: 22
                ) {
                    ForEach(rooms) { room in
                        Button {
                            open(room)
                        } label: {
                            LiveRoomCard(room: room)
                        }
                        .buttonStyle(MacRoomCardButtonStyle())
                        .macRoomCardHoverEffect()
                        .modifier(MacHomeRoomAccessibility(room: room))
                    }
                }
                .padding(24)
            }
        }
        .background(AppConstants.Colors.primaryBackground)
        .navigationTitle(title)
    }

    private func open(_ room: LiveModel) {
        if openMode == .favorite, room.liveState == LiveState.close.rawValue,
           !MacRoomPlaybackRouting.isOnDemand(room) {
            toastManager.show(icon: "tv.slash", message: "主播已下播")
        } else {
            fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
        }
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
