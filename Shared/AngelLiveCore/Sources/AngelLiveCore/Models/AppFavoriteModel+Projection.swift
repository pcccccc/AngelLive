import Foundation

extension AppFavoriteModel {
    // MARK: - 直播与影视/短剧收藏投影

    /// 解析单条收藏的内容归类（优先已安装插件 manifest，未安装时回退持久化 `contentCategory`）。
    public func contentCategory(for room: LiveModel) -> FavoriteContentCategory {
        _ = catalogUpdateVersion
        return contentCategoryResolver(room)
    }

    /// 仅包含直播（及直链/M3U）收藏，保持当前展示顺序。
    public var liveRoomList: [LiveModel] {
        _ = catalogUpdateVersion
        return roomList.filter { contentCategoryResolver($0) == .live }
    }

    /// 仅包含长视频/点播与短剧收藏，保持当前收藏顺序。
    public var onDemandRoomList: [LiveModel] {
        _ = catalogUpdateVersion
        return roomList.filter { contentCategoryResolver($0).isOnDemand }
    }

    /// 按当前全局收藏分组样式组织的直播收藏分组（不含点播/短剧）。
    public var liveGroupedRoomList: [FavoriteLiveSectionModel] {
        groupedRoomList
    }

    /// 按指定分组样式组织直播收藏分组（不含点播/短剧）。
    public func liveGroupedRoomList(style: AngelLiveFavoriteStyle) -> [FavoriteLiveSectionModel] {
        liveRoomList.groupedBySections(style: style)
    }

    /// 三端根视图随安装目录更新此快照。首个快照到达前也以本地目录为准。
    public var installedOnDemandCapabilities: OnDemandCapabilities {
        catalogCapabilities ?? PlatformHostBehavior.installedOnDemandCapabilities
    }

    private var savedOnDemandKinds: OnDemandCapabilities {
        _ = catalogUpdateVersion
        var kinds: OnDemandCapabilities = []
        for room in roomList {
            kinds.formUnion(OnDemandCapabilities(contentCategoryResolver(room)))
            if kinds == [.shortDrama, .longVideo] { break }
        }
        return kinds
    }

    public var onDemandFavoriteTitle: String? {
        let installed = installedOnDemandCapabilities
        if installed == [.shortDrama, .longVideo] { return installed.title }
        return installed.union(savedOnDemandKinds).title
    }

    public var shouldShowFavoriteCategorySwitch: Bool { onDemandFavoriteTitle != nil }

    /// 仅在用户确实收藏了两类作品时提供筛选，避免产生空选项。
    public var availableOnDemandFilters: [OnDemandFavoriteFilter] {
        savedOnDemandKinds == [.shortDrama, .longVideo] ? OnDemandFavoriteFilter.allCases : [.all]
    }

    /// 按筛选类型、搜索词与排序方式查询影视与短剧收藏（零网络请求）。
    public func onDemandFavorites(
        filter: OnDemandFavoriteFilter = .all,
        searchText: String = "",
        sortOrder: OnDemandFavoriteSortOrder = .recentlyWatched,
        progressByRoomID: [String: OnDemandFavoriteProgressSummary] = [:]
    ) -> [LiveModel] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = onDemandRoomList.filter { room in
            guard filter.matches(contentCategoryResolver(room)) else { return false }
            guard !keyword.isEmpty else { return true }
            return room.roomTitle.lowercased().contains(keyword)
                || room.userName.lowercased().contains(keyword)
        }

        switch sortOrder {
        case .favoriteOrder:
            return filtered
        case .recentlyWatched:
            guard !progressByRoomID.isEmpty else { return filtered }
            return filtered.enumerated()
                .sorted { lhs, rhs in
                    let leftDate = progressByRoomID[lhs.element.id]?.lastWatchedAt
                    let rightDate = progressByRoomID[rhs.element.id]?.lastWatchedAt
                    switch (leftDate, rightDate) {
                    case let (l?, r?) where l != r:
                        return l > r
                    case (_?, nil):
                        return true
                    case (nil, _?):
                        return false
                    default:
                        return lhs.offset < rhs.offset
                    }
                }
                .map(\.element)
        }
    }

    /// 使用本地 `OnDemandProgressLookup` 已缓存快照查询影视与短剧收藏。
    @MainActor
    public func onDemandFavorites(
        filter: OnDemandFavoriteFilter = .all,
        searchText: String = "",
        sortOrder: OnDemandFavoriteSortOrder = .recentlyWatched,
        progressLookup: OnDemandProgressLookup = .shared
    ) -> [LiveModel] {
        let progress = progressLookup.cachedLookup(for: onDemandRoomList)
        return onDemandFavorites(
            filter: filter,
            searchText: searchText,
            sortOrder: sortOrder,
            progressByRoomID: progress
        )
    }

    func liveMembers(in members: [LiveModel]) -> [LiveModel] {
        members.filter { contentCategoryResolver($0) == .live }
    }

    public func favoriteKey(for room: LiveModel) -> String {
        let identityKey = favoriteIdentityKeysByLiveType[room.liveType.rawValue]
            ?? membershipIdentities[room.liveType.rawValue]
            ?? PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
        return AppFavoriteModel.favoriteUniqueKey(for: room, identityKey: identityKey)
    }

    public func isFavorited(room: LiveModel) -> Bool {
        let keys = favoriteKeys
        guard let identity = membershipIdentities[room.liveType.rawValue] else { return false }
        return keys.contains(Self.favoriteUniqueKey(for: room, identityKey: identity))
    }

    @MainActor
    private var prioritizesPinnedLive: Bool {
        #if os(tvOS)
        favoriteRetryCoordinator?.isPluginSyncEnabled == true || roomList.contains {
            DirectStreamPlatformIdentity.isDirectStream($0.liveType) || PlaylistPlatformIdentity.isPlaylist($0.liveType)
        }
        #else
        false
        #endif
    }

    /// 只调整在播分组。未置顶和相同置顶时间的房间保留既有相对顺序。
    static func sortedForDisplay(_ rooms: [LiveModel], prioritizePinnedLive: Bool) -> [LiveModel] {
        var sorted = rooms.sortedByLiveState()
        guard prioritizePinnedLive else { return sorted }
        let liveEnd = sorted.firstIndex { $0.liveState != LiveState.live.rawValue } ?? sorted.endIndex
        sorted[..<liveEnd].sort { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
        return sorted
    }

    @MainActor
    func applyRoomList(_ rooms: [LiveModel], membershipChanged: Bool = true) {
        let sorted = Self.sortedForDisplay(rooms, prioritizePinnedLive: prioritizesPinnedLive)
        let style = AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) ?? .liveState
        displayedRooms = sorted
        if membershipChanged { rebuildFavoriteKeys() }
        groupedRoomList = liveMembers(in: sorted).groupedBySections(style: style)
        listVersion &+= 1
    }

    /// 成员同步只决定哪些收藏存在；已在内存中刷新的直播状态不被较旧成员快照覆盖。
    /// 若快照内容与当前展示列表完全一致，则跳过重建分组与 listVersion 递增，避免无变更刷新风暴。
    @MainActor
    func applyMembershipSnapshot(_ members: [LiveModel]) {
        let merged = AppFavoriteModel.mergingMembership(members, preserving: roomList)
        let sorted = Self.sortedForDisplay(merged, prioritizePinnedLive: prioritizesPinnedLive)
        let hasRenderedSections = !groupedRoomList.isEmpty || liveMembers(in: sorted).isEmpty
        if hasRenderedSections && Self.roomsHaveIdenticalPresentation(sorted, displayedRooms) {
            return
        }
        applyRoomList(merged)
    }

    private static func roomsHaveIdenticalPresentation(_ lhs: [LiveModel], _ rhs: [LiveModel]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { a, b in
            a.liveType == b.liveType
                && a.roomId == b.roomId
                && a.userId == b.userId
                && a.userName == b.userName
                && a.roomTitle == b.roomTitle
                && a.roomCover == b.roomCover
                && a.userHeadImg == b.userHeadImg
                && a.liveState == b.liveState
                && a.liveWatchedCount == b.liveWatchedCount
                && a.contentCategory == b.contentCategory
                && FavoriteSyncEngine.cloudDatesEqual(a.identityUpdatedAt, b.identityUpdatedAt)
                && FavoriteSyncEngine.cloudDatesEqual(a.pinnedAt, b.pinnedAt)
        }
    }

    /// 插件安装、卸载或原地更新后，旧目录下的刷新结果不能阻止新目录刷新。
    @MainActor
    @discardableResult
    public func updateFavoriteRefreshCatalog(_ plugins: [String: SandboxPluginMetadata]) -> Bool {
        let snapshot = Set(plugins.values)
        defer { favoriteCatalogSnapshot = snapshot }
        let isFirstSnapshot = favoriteCatalogSnapshot == nil
        let capabilities = PlatformHostBehavior.installedOnDemandCapabilities(in: plugins)
        let changed = !isFirstSnapshot && (favoriteCatalogSnapshot != snapshot || catalogCapabilities != capabilities)
        if catalogCapabilities != capabilities { catalogCapabilities = capabilities }
        if isFirstSnapshot || changed {
            catalogUpdateVersion &+= 1
            if !displayedRooms.isEmpty {
                let style = AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) ?? .liveState
                groupedRoomList = liveRoomList.groupedBySections(style: style)
                listVersion &+= 1
            }
        }
        guard changed else { return false }
        favoriteCatalogRevision &+= 1
        return true
    }

    @MainActor
    public func refreshView() {
        // 使用抽取的分组方法，消除重复代码（仅包含直播收藏，点播/短剧由 onDemandRoomList 承载）。
        let style = AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) ?? .liveState
        self.groupedRoomList = liveRoomList.groupedBySections(style: style)
        listVersion &+= 1
    }
}
