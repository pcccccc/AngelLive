//
//  FavoriteMainView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/10/11.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

/// LiveModel equality uses room identity. Update presentation metadata independently
/// so a bookmark rename reaches cards, the play queue and Top Shelf without a sync.
nonisolated struct TVDirectStreamTitles: Equatable {
    private let byID: [String: String]

    init(bookmarks: [StreamBookmark]) {
        byID = Dictionary(bookmarks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    func applying(to rooms: [LiveModel]) -> [LiveModel] {
        guard !byID.isEmpty else { return rooms }
        return rooms.map { applying(to: $0) }
    }

    func applying(to room: LiveModel) -> LiveModel {
        guard DirectStreamPlatformIdentity.isDirectStream(room.liveType),
              let title = byID[room.roomId],
              title != room.roomTitle || title != room.userName else { return room }
        return LiveModel(
            userName: title, roomTitle: title, roomCover: room.roomCover, userHeadImg: room.userHeadImg,
            liveType: room.liveType, liveState: room.liveState, userId: room.userId, roomId: room.roomId,
            liveWatchedCount: room.liveWatchedCount, identityUpdatedAt: room.identityUpdatedAt, pinnedAt: room.pinnedAt
        )
    }
}

struct FavoriteMainView: View {
    let streamTitles: TVDirectStreamTitles
    @State private var titleRevision = 0
    @Environment(LiveViewModel.self) private var liveViewModel
    @Environment(AppState.self) private var appViewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inactiveSince: ContinuousClock.Instant?
    @State private var firstLoad = true
    @State private var isVisible = false
    @State private var isManualRefreshRunning = false
    @State private var refreshCycle = 0
    @State private var clockTick = Date()
    // 卡片是全屏页的呈现者，播放中取消收藏或刷新分组时保留原卡片，关闭后再展示最新列表。
    @State private var coveredRooms: [LiveModel]?

    private var favorites: AppFavoriteModel { appViewModel.favoriteViewModel }
    private var displayedRooms: [LiveModel] { streamTitles.applying(to: favorites.roomList) }

    private var groupsByPlatform: Bool {
        AngelLiveFavoriteStyle(
            rawValue: appViewModel.generalSettingsViewModel.globalGeneralSettingFavoriteStyle
        ) == .section
    }

    private var favoriteSections: [FavoriteSection] {
        let rooms = coveredRooms ?? displayedRooms
        let byPlatform = groupsByPlatform
        // 分组和播放器使用同一份全局顺序。收藏主键还支持以主播为身份及房间号缺失的情况。
        var seen = Set<FavoriteItem.ID>()
        var groups: [FavoriteSection.ID: [FavoriteItem]] = [:]
        for (index, room) in rooms.enumerated() {
            let key = FavoriteItem.ID(source: room.liveType, key: favorites.favoriteKey(for: room))
            guard seen.insert(key).inserted else { continue }
            let group: FavoriteSection.ID = byPlatform ? .platform(room.liveType) : .state(room.liveStateFormat())
            groups[group, default: []].append(FavoriteItem(id: key, index: index, room: room))
        }
        if byPlatform {
            return groups.map { FavoriteSection(id: $0.key, items: $0.value) }.sorted { lhs, rhs in
                let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                if order == .orderedSame, case .platform(let a) = lhs.id, case .platform(let b) = rhs.id {
                    return a.rawValue < b.rawValue
                }
                return order == .orderedAscending
            }
        }
        // 与 Core 的 groupedByDisplayLiveState 一致，缺失或未知的原始值按其显示状态合并。
        return LiveStateDisplayName.sortOrder.compactMap { name in
            let id = FavoriteSection.ID.state(name)
            guard let items = groups[id] else { return nil }
            return FavoriteSection(id: id, items: items)
        }
    }

    var body: some View {
        let sections = favoriteSections
        GeometryReader { geometry in
            let available = geometry.size.width - 2 * TVLayout.horizontalSafeArea
            let width = TVLayout.roomCardWidth(in: available)
            VStack(alignment: .leading, spacing: 0) {
                if sections.isEmpty {
                    emptyFavorites
                } else {
                    favoriteList(sections, width: width)
                }
            }
            .overlay(alignment: .top) {
                // 远离列表顶部时也提供按键反馈。短请求沿用现有圆环的最短显示时间。
                TVFavoriteRefreshIndicator(
                    isRefreshing: isManualRefreshRunning || favorites.isFavoriteStatusRefreshing,
                    refreshCycle: refreshCycle
                )
            }
            .padding(.horizontal, TVLayout.horizontalSafeArea)
            .padding(.top, max(0, TVLayout.rootContentTopInset - geometry.safeAreaInsets.top))
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .background { TVCanvasBackground() }
        .tvRoomCardFeedback(liveViewModel)
        .onChange(of: favorites.listVersion) { _, _ in
            // 慢请求在前台预算结束后仍会回写，播放列表也要跟随这些增量结果。
            liveViewModel.roomList = displayedRooms
        }
        .onChange(of: streamTitles) { _, _ in
            titleRevision &+= 1
            liveViewModel.roomList = displayedRooms
        }
        .onReceive(NotificationCenter.default.publisher(for: SimpleLiveNotificationNames.favoriteRefresh)) { _ in
            // currentRoom 在卡片聚焦时就已赋值，不能用来判断播放器是否覆盖了列表。
            guard canRefresh else { return }
            getViewStateAndFavoriteList(manual: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                clockTick = Date()
                defer { inactiveSince = nil }
                if let inactiveSince, inactiveSince.duration(to: .now) > .seconds(300), canRefresh {
                    if favorites.shouldSync(reason: .foregroundReturn) {
                        getViewStateAndFavoriteList(reason: .foregroundReturn)
                    }
                }
            } else if inactiveSince == nil, isVisible, coveredRooms == nil {
                inactiveSince = .now
            }
        }
        .onAppear {
            isVisible = true
            clockTick = Date()
            liveViewModel.roomList = displayedRooms
            if firstLoad {
                firstLoad = false
                if favorites.shouldSync(reason: .coldStart) {
                    getViewStateAndFavoriteList(reason: .coldStart)
                }
            } else if favorites.shouldSync(reason: .pageAppear) {
                getViewStateAndFavoriteList(reason: .pageAppear)
            }
        }
        .task(id: isVisible) {
            guard isVisible else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                clockTick = Date()
            }
        }
        .onDisappear {
            isVisible = false
            inactiveSince = nil
        }
    }

    private func favoriteList(_ sections: [FavoriteSection], width: CGFloat) -> some View {
        let spacing = TVLayout.gridCardSpacing
        let columns = Array(repeating: GridItem(.fixed(width), spacing: spacing), count: TVLayout.gridColumns)
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if !favorites.roomList.isEmpty {
                    syncStatusBar(cardWidth: width)
                }
                LazyVStack(alignment: .leading, spacing: spacing) {
                    ForEach(sections) { section in
                        let platformPluginId: String? = {
                            if case .platform(let liveType) = section.id {
                                return SandboxPluginCatalog.platform(for: liveType)?.pluginId ?? liveType.rawValue
                            }
                            return nil
                        }()
                        VStack(alignment: .leading, spacing: 24) {
                            FavoriteSectionHeader(
                                title: section.title,
                                count: section.items.count,
                                showsRefreshHint: section.id == sections.first?.id,
                                relativeRefreshText: favorites.relativeLastRefreshText(at: clockTick),
                                isStale: favorites.shouldShowStaleRefreshIndicator(at: clockTick)
                                    || favorites.isFavoriteDataStale(at: clockTick),
                                isRefreshingAll: isManualRefreshRunning || favorites.isFavoriteStatusRefreshing,
                                platformPluginId: platformPluginId,
                                isRefreshingPlatform: platformPluginId.map { favorites.refreshingPluginIds.contains($0) } ?? false,
                                onRefreshAll: {
                                    getViewStateAndFavoriteList(manual: true)
                                },
                                onRefreshPlatform: { pluginId in
                                    Task { @MainActor in
                                        await favorites.refreshPlugin(pluginId)
                                    }
                                }
                            )
                            if section.usesGrid {
                                LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
                                    cards(in: section, width: width)
                                }
                            } else {
                                ScrollView(.horizontal) {
                                    LazyHStack(alignment: .top, spacing: spacing) {
                                        cards(in: section, width: width)
                                    }
                                }
                                .scrollClipDisabled()
                            }
                        }
                        .focusSection()
                    }
                }
            }
            .padding(.bottom, TVLayout.verticalSafeArea)
        }
        .scrollClipDisabled()
    }

    private func cards(in section: FavoriteSection, width: CGFloat) -> some View {
        let coverHeight = TVLayout.roomCoverHeight(for: width)
        return ForEach(section.items) { item in
            LiveCardView(
                index: item.index,
                currentLiveModel: item.room,
                contentRevision: favorites.listVersion &+ titleRevision,
                cardWidth: width,
                coverHeight: coverHeight,
                showsPinAction: true,
                onCoverPresentationChange: { presented in
                    coveredRooms = presented ? displayedRooms : nil
                },
                showsPlatformBadge: !groupsByPlatform
            )
            .frame(width: width)
            .frame(minHeight: TVLayout.roomCardHeight(for: width), alignment: .top)
            .accessibilityElement(children: .combine)
            .accessibilityActions {
                FavoritePinButton(favorites: favorites, room: item.room)
            }
        }
    }

    private var canRefresh: Bool {
        isVisible && appViewModel.selection == 0 && coveredRooms == nil && !appViewModel.showDeepLinkPlayer
    }

    private var syncMessage: String? {
        if isManualRefreshRunning { return "正在刷新收藏…" }
        if favorites.cloudReturnError {
            return favorites.roomList.isEmpty ? "收藏同步失败" : "收藏同步失败，仍可浏览本机收藏"
        }
        if favorites.isLoading { return "正在读取收藏…" }
        if favorites.isFavoriteStatusRefreshing { return "正在刷新直播状态…" }
        if favorites.favoriteICloudSyncEnabled && favorites.isCloudSyncing { return "正在同步收藏…" }
        return nil
    }

    private func syncStatusBar(cardWidth: CGFloat) -> some View {
        let message = syncMessage
        let hasError = favorites.cloudReturnError && !isManualRefreshRunning
        return VStack(spacing: 0) {
            if let message {
                HStack(spacing: 16) {
                    Label(message, systemImage: hasError ? "exclamationmark.icloud" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if hasError {
                        Button("重试") {
                            getViewStateAndFavoriteList(manual: true)
                        }
                        .buttonStyle(.bordered)
                        .fixedSize()
                        .accessibilityIdentifier("favorites.retry")
                    }
                }
                .font(TVTypography.cardMeta)
                // 为列表中间的悬浮刷新圆环留出位置，长文案优先保留重试按钮。
                .frame(maxWidth: cardWidth * 2, minHeight: TVLayout.minControlSize, alignment: .leading)
                .focusSection()
                .padding(.bottom, 24)
                .transition(.opacity)
            }
        }
        .animation(TVMotion.detailCrossfade(reduceMotion: reduceMotion), value: message)
    }

    // 空列表加载时仍保留两个焦点目标，遥控器可随时返回侧栏。
    private var emptyFavorites: some View {
        let hasError = favorites.shouldShowBlockingCloudError
        let hasSource = appViewModel.capabilities.hasAnyPlayableSource
        let guidance = hasSource ? "观看时添加收藏，就能在这里快速找到喜欢的内容。" : "前往「平台」添加直播流链接、M3U 播放列表或订阅源。"
        let message = hasError ? cloudErrorExplanation : (syncMessage ?? guidance)
        return AppEmptyStateView(
            icon: hasError ? .cloud : .star,
            tone: hasError ? .warning : .accent,
            surface: .page,
            title: hasError ? "云端收藏暂不可用" : "暂无收藏"
        ) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .tvReadableCopy(maxWidth: 720, textAlignment: .center, frameAlignment: .center)
            HStack(spacing: 24) {
                Button {
                    appViewModel.selection = 1
                } label: {
                    Label(hasSource ? "去观看" : "前往平台", systemImage: hasSource ? "play.fill" : "square.stack.3d.up.fill")
                }
                .buttonStyle(TVPillButtonStyle(idleFill: .white.opacity(hasError ? 0.08 : 0.18)))
                .focusEffectDisabled()
                .accessibilityIdentifier("favorites.browse")

                Button {
                    getViewStateAndFavoriteList(manual: true)
                } label: {
                    Label(hasError ? "重试同步" : "刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(TVPillButtonStyle(idleFill: .white.opacity(hasError ? 0.18 : 0.08)))
                .focusEffectDisabled()
                .accessibilityIdentifier("favorites.refresh")
            }
            .focusSection()
        }
    }

    private var cloudErrorExplanation: String {
        if favorites.lastSyncError?.kind == .notSignedIn || favorites.cloudKitStateString.hasPrefix("未登录") {
            return "请先在系统设置中登录 iCloud，再重试同步收藏。"
        }
        return favorites.lastSyncError?.displayText ?? favorites.cloudKitStateString.replacingOccurrences(
            of: "系统设置-用户和账户", with: "系统设置中的「用户和账户」"
        )
    }

    private func getViewStateAndFavoriteList(
        manual: Bool = false,
        reason: FavoriteAutoRefreshReason = .pageAppear
    ) {
        if manual {
            // 仅合并连续手动按键；自动刷新不能拦截用户发起的新一轮刷新。
            guard !isManualRefreshRunning else { return }
            isManualRefreshRunning = true
            refreshCycle &+= 1
        }
        Task { @MainActor in
            if manual {
                await favorites.pullToRefresh()
                isManualRefreshRunning = false
                clockTick = Date()
            } else {
                await favorites.syncWithActor(reason: reason)
                clockTick = Date()
            }
        }
    }
}

/// 长按菜单和辅助功能操作共用相同的收藏目标，不读取可能已移走的焦点。
struct FavoritePinButton: View {
    let favorites: AppFavoriteModel
    let room: LiveModel

    var body: some View {
        let pinned = room.pinnedAt != nil
        Button {
            Task { @MainActor in
                guard favorites.isPinned(room) == pinned else { return }
                await favorites.setFavoritePinned(!pinned, for: room)
            }
        } label: {
            Label(pinned ? "取消置顶" : "置顶主播", systemImage: pinned ? "pin.slash" : "pin")
        }
    }
}

private struct FavoriteItem: Identifiable {
    struct ID: Hashable {
        let source: LiveType
        let key: String
    }

    let id: ID
    let index: Int
    let room: LiveModel
}

private struct FavoriteSection: Identifiable {
    enum ID: Hashable {
        case platform(LiveType)
        case state(String)
    }

    let id: ID
    let title: String
    let items: [FavoriteItem]

    init(id: ID, items: [FavoriteItem]) {
        self.id = id
        self.items = items
        switch id {
        case .platform(let source): title = LiveParseTools.getLivePlatformName(source)
        case .state(let name): title = name
        }
    }

    var usesGrid: Bool {
        switch id {
        case .platform: true
        case .state(let name): name == LiveStateDisplayName.live
        }
    }
}

private struct FavoriteSectionHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let count: Int
    let showsRefreshHint: Bool
    let relativeRefreshText: String?
    let isStale: Bool
    let isRefreshingAll: Bool
    let platformPluginId: String?
    let isRefreshingPlatform: Bool
    let onRefreshAll: () -> Void
    let onRefreshPlatform: (String) -> Void

    private var refreshHintLabel: String {
        if let relativeRefreshText {
            return isStale
                ? "\(relativeRefreshText) · 按 ⏯ 刷新"
                : "\(relativeRefreshText) · ⏯ 刷新"
        }
        return "⏯ 刷新"
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(dynamicTypeSize.isAccessibilitySize ? .title2.bold() : TVTypography.sectionTitle)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .accessibilityAddTraits(.isHeader)

            Text("\(count)")
                .font(TVTypography.cardMeta.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(.gray.opacity(0.3), in: Capsule())
                .fixedSize()

            Spacer(minLength: 0)

            if let platformPluginId {
                Button {
                    onRefreshPlatform(platformPluginId)
                } label: {
                    HStack(spacing: 8) {
                        if isRefreshingPlatform {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("刷新本平台")
                    }
                    .font(TVTypography.cardMeta)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingPlatform)
                .accessibilityLabel("刷新\(title)")
            }

            if showsRefreshHint {
                Button(action: onRefreshAll) {
                    HStack(spacing: 8) {
                        if isStale && !isRefreshingAll {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                        }
                        Text(refreshHintLabel)
                            .font(TVTypography.cardMeta)
                            .foregroundStyle(isStale ? Color.accentColor : .secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingAll)
                .fixedSize()
                .accessibilityLabel("刷新收藏，或按遥控器播放暂停键刷新")
            }
        }
    }
}
