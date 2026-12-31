import Foundation

extension AppFavoriteModel {
    /// 直播状态刷新与 CloudKit 成员同步分别拥有状态；页面菊花只跟随前台预算。
    public var isFavoriteStatusRefreshing: Bool {
        if case .refreshing = favoriteForegroundPhase { return true }
        return false
    }

    public var pendingPluginIds: Set<String> {
        switch favoriteForegroundPhase {
        case .finished(_, let pending): pending
        case .refreshing:
            Set(pluginRefreshPhases.compactMap { pluginId, phase in
                if case .pending = phase { return pluginId }
                return nil
            })
        case .idle: []
        }
    }

    /// 距离上次收藏刷新是否已达到陈旧阈值（≥ 5 分钟）。
    @MainActor
    public func isFavoriteDataStale(at date: Date? = nil) -> Bool {
        guard let lastFavoriteRefreshTime else { return false }
        let current = date ?? refreshNow()
        return current.timeIntervalSince(lastFavoriteRefreshTime) >= Self.staleIndicatorThreshold
    }

    /// 平衡档且直播收藏数据陈旧（≥ 5 分钟）时点亮原生刷新按钮微点。
    @MainActor
    public func shouldShowStaleRefreshIndicator(at date: Date? = nil) -> Bool {
        guard !liveRoomList.isEmpty, !isFavoriteStatusRefreshing else { return false }
        return currentRefreshStrategy.showsStaleRefreshCue && isFavoriteDataStale(at: date)
    }

    /// 供三端导航栏 / 分组头展示的相对刷新时间文案（如「刚刚」「2 分钟前」）。
    @MainActor
    public func relativeLastRefreshText(at date: Date? = nil) -> String? {
        FavoriteRefreshTimeFormatter.relativeText(since: lastFavoriteRefreshTime, now: date ?? refreshNow())
    }

    public func freshness(for room: LiveModel) -> FavoriteStatusFreshness? {
        favoriteStatusFreshness[favoriteKey(for: room)]
    }

    /// 启动新代际并只等待页面前台预算；事件消费任务继续持有慢请求的增量结果。
    /// 仅对 `.live` 收藏发起直播状态轮询，长视频与短剧成员完全隔离不发网。
    @MainActor
    func refreshStatesAndApply(
        members: [LiveModel],
        trigger: FavoriteRefreshTrigger
    ) async {
        let liveTargets = liveMembers(in: members)
        if let starting = favoriteRefreshStartTask {
            let handle = await starting.value
            if trigger == .automatic, matchesRefreshedInputs(liveTargets) {
                await handle?.foregroundCompletion.value
            } else {
                // Serialize creation before replacing the session; do not wait for
                // the previous generation's foreground or network work to finish.
                await refreshStatesAndApply(members: members, trigger: trigger)
            }
            return
        }

        if trigger == .automatic,
           matchesRefreshedInputs(liveTargets),
           let generationID = activeFavoriteRefreshGenerationID,
           let foregroundCompletion = activeFavoriteForegroundCompletion {
            Logger.debug(
                "[FavoriteRefresh] coalesced automatic refresh into generation=\(generationID)",
                category: .favorite
            )
            await foregroundCompletion.value
            return
        }

        if trigger == .automatic, !needsAutomaticRefresh(members: liveTargets) {
            return
        }

        // Publish the shared task before the first suspension. MainActor alone
        // does not prevent another caller entering while plugin resolution awaits.
        let catalogRevision = favoriteCatalogRevision
        let expired: [LiveModel]?
        if trigger == .automatic, !liveTargets.isEmpty {
            let candidates = expiredMembers(in: liveTargets)
            if candidates.isEmpty {
                // 仅删减成员或全部直播房间仍在 5 分钟有效期内：同步收敛 refreshedRoomKeys，不发起网络请求。
                refreshedRoomKeys = Set(liveTargets.map { favoriteKey(for: $0) })
                return
            }
            expired = candidates
        } else {
            expired = nil
        }
        let targetMembers = expired ?? liveTargets
        let isIncremental = expired != nil && targetMembers.count < liveTargets.count
        let preserveTimestamp = isIncremental
            && lastFavoriteRefreshTime.map { refreshNow().timeIntervalSince($0) < Self.roomFreshnessTTL } == true

        let starting = Task { @MainActor in
            let handle = await startFavoriteRefresh(
                members: targetMembers,
                allMembers: members,
                allLiveMembers: liveTargets,
                trigger: trigger,
                catalogRevision: catalogRevision,
                incremental: isIncremental,
                preservesRefreshTimestamp: preserveTimestamp
            )
            favoriteRefreshStartTask = nil
            return handle
        }
        favoriteRefreshStartTask = starting
        let handle = await starting.value
        await handle?.foregroundCompletion.value
    }

    @MainActor
    func expiredMembers(in members: [LiveModel], at date: Date? = nil) -> [LiveModel] {
        guard !members.isEmpty else { return [] }
        if refreshedCatalogRevision != favoriteCatalogRevision {
            return members
        }
        let current = date ?? refreshNow()
        return members.filter { room in
            let key = favoriteKey(for: room)
            if hasActiveFavoriteRefresh, favoriteStatusFreshness[key] == .refreshing {
                return false
            }
            guard let refreshedAt = favoriteLastRefreshedAt[key] else { return true }
            return current.timeIntervalSince(refreshedAt) >= Self.roomFreshnessTTL
        }
    }

    @MainActor
    private func neverRefreshedMembers(in members: [LiveModel]) -> [LiveModel] {
        guard !members.isEmpty else { return [] }
        if refreshedCatalogRevision != favoriteCatalogRevision {
            return members
        }
        return members.filter { favoriteLastRefreshedAt[favoriteKey(for: $0)] == nil }
    }

    @MainActor
    private func matchesRefreshedInputs(_ members: [LiveModel]) -> Bool {
        guard refreshedCatalogRevision == favoriteCatalogRevision,
              let refreshedRoomKeys else { return false }
        let currentKeys = Set(members.map { favoriteKey(for: $0) })
        // 清空全部收藏时仍允许收口 UI；删减部分收藏时剩余成员均已刷新，不作废其余房间冷却。
        if currentKeys.isEmpty { return refreshedRoomKeys.isEmpty }
        return currentKeys.isSubset(of: refreshedRoomKeys)
    }

    @MainActor
    private func needsAutomaticRefresh(members: [LiveModel]) -> Bool {
        if members.isEmpty {
            guard matchesRefreshedInputs(members), let lastFavoriteRefreshTime else { return true }
            return refreshNow().timeIntervalSince(lastFavoriteRefreshTime) >= Self.roomFreshnessTTL
        }
        return !expiredMembers(in: members).isEmpty
    }

    @MainActor
    var hasActiveFavoriteRefresh: Bool {
        favoriteRefreshStartTask != nil || activeFavoriteRefreshGenerationID != nil
    }

    /// 按当前刷新策略与 5 分钟房间级 freshness 冷却判断是否需要自动刷新。
    /// - `.balanced`: 冷启动按优先级刷新；5 分钟内回页零请求；超 5 分钟回页不自动全量扫（仅新加入房间或目录变化时增量刷新）。
    /// - `.automatic`: 冷启动及离开超 5 分钟返回时自动静默刷新过期房间。
    /// - `.manualOnly`: 除本地缓存为空的首次加载外不自动刷新。
    @MainActor
    public func shouldSync(reason: FavoriteAutoRefreshReason = .pageAppear) -> Bool {
        let liveTargets = liveRoomList
        if hasActiveFavoriteRefresh, matchesRefreshedInputs(liveTargets) { return false }
        let strategy = currentRefreshStrategy
        switch strategy {
        case .manualOnly:
            if reason == .coldStart, roomList.isEmpty, lastFavoriteRefreshTime == nil {
                return true
            }
            return false
        case .balanced:
            switch reason {
            case .coldStart:
                return lastFavoriteRefreshTime == nil ? needsAutomaticRefresh(members: liveTargets) : false
            case .catalogChanged:
                return needsAutomaticRefresh(members: liveTargets)
            case .pageAppear, .foregroundReturn:
                if lastFavoriteRefreshTime == nil {
                    return needsAutomaticRefresh(members: liveTargets)
                }
                if refreshedCatalogRevision != favoriteCatalogRevision {
                    return true
                }
                if liveTargets.isEmpty {
                    return refreshedRoomKeys?.isEmpty == false
                }
                return !neverRefreshedMembers(in: liveTargets).isEmpty
            }
        case .automatic:
            return needsAutomaticRefresh(members: liveTargets)
        }
    }

    @MainActor
    public func syncWithActor(reason: FavoriteAutoRefreshReason = .pageAppear) async {
        await syncWithActor(reason: reason, allowsFollowUp: true)
    }

    @MainActor
    private func syncWithActor(reason: FavoriteAutoRefreshReason, allowsFollowUp: Bool) async {
        if let task = automaticFavoriteSyncTask {
            await task.value
            if allowsFollowUp, !matchesRefreshedInputs(liveRoomList), shouldSync(reason: reason) {
                await syncWithActor(reason: reason, allowsFollowUp: false)
            }
            return
        }
        let task = Task { @MainActor in
            await performAutomaticFavoriteSync(reason: reason)
            automaticFavoriteSyncTask = nil
        }
        automaticFavoriteSyncTask = task
        await task.value
    }

    @MainActor
    private func performAutomaticFavoriteSync(reason: FavoriteAutoRefreshReason) async {
        // 本地优先:先用本地数据秒显(仅当内存为空,避免整页重建导致滚动卡顿)。
        let local = await localStore.load()
        let hasExistingData = !roomList.isEmpty
        if !hasExistingData {
            if local.isEmpty {
                roomList.removeAll()
                groupedRoomList.removeAll()
            } else {
                applyRoomList(local)
            }
        }
        cloudReturnError = false
        syncProgressInfo = ("", "", "", 0, 0)
        // 有(本地或旧)数据时不显示 loading 骨架屏，保持列表可滚动
        self.isLoading = roomList.isEmpty

        let effectiveMembers = roomList.isEmpty ? local : roomList
        let effectiveLiveMembers = liveMembers(in: effectiveMembers)
        let strategy = currentRefreshStrategy
        let shouldRefreshStates: Bool = {
            switch strategy {
            case .manualOnly:
                // 仅手动档：除本地缓存为空外不自动全量刷
                return local.isEmpty && !hasExistingData
            case .balanced:
                switch reason {
                case .coldStart:
                    return lastFavoriteRefreshTime == nil
                case .catalogChanged:
                    return true
                case .pageAppear, .foregroundReturn:
                    if lastFavoriteRefreshTime == nil || refreshedCatalogRevision != favoriteCatalogRevision {
                        return true
                    }
                    return !neverRefreshedMembers(in: effectiveLiveMembers).isEmpty
                }
            case .automatic:
                return true
            }
        }()

        // iCloud 关闭:纯本地,按策略刷新直播状态。
        guard favoriteICloudSyncEnabled else {
            if shouldRefreshStates {
                await refreshStatesAndApply(members: effectiveMembers, trigger: .automatic)
            }
            isLoading = false
            cloudKitReady = false
            syncStatus = .success
            cloudKitStateString = "iCloud 同步已关闭(仅本地)"
            lastSyncError = nil
            return
        }

        beginCloudMembershipSync()
        if shouldRefreshStates {
            await refreshStatesAndApply(members: effectiveMembers, trigger: .automatic)
        }
        isLoading = false
    }

    /// 下拉刷新专用方法 - 不清空数据，保持 List 结构稳定
    @MainActor
    public func pullToRefresh() async {
        if let task = manualFavoriteSyncTask {
            await task.value
            return
        }
        let task = Task { @MainActor in
            await performManualFavoriteRefresh()
            manualFavoriteSyncTask = nil
        }
        manualFavoriteSyncTask = task
        await task.value
    }

    @MainActor
    private func performManualFavoriteRefresh() async {
        let local = await localStore.load()
        let members = roomList.isEmpty ? local : roomList

        // iCloud 关闭:纯本地刷新直播状态。
        guard favoriteICloudSyncEnabled else {
            await refreshStatesAndApply(members: members, trigger: .manual)
            cloudKitReady = false
            syncStatus = .success
            cloudKitStateString = "iCloud 同步已关闭(仅本地)"
            lastSyncError = nil
            return
        }

        beginCloudMembershipSync(force: true)
        await refreshStatesAndApply(members: members, trigger: .manual)
    }
}
