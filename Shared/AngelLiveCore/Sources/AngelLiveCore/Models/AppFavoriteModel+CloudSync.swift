import Foundation

extension AppFavoriteModel {
    /// 三端统一的「数据同步」状态展示文案,设置页/同步页共用,避免各端各写一套。
    /// 关同步 = 已关闭(仅本地);开启时按 syncStatus 走:同步中 / 已同步 / 具体原因。
    @MainActor public var syncStatusDisplayText: String {
        guard favoriteICloudSyncEnabled else { return "已关闭(仅本地)" }
        switch syncStatus {
        case .syncing:
            return "正在同步..."
        case .success:
            return "已同步"
        case .error, .notLoggedIn:
            return cloudKitStateString
        }
    }

    /// 收藏页顶部「正在同步收藏…」提示条是否展示:同步进行中即展示,完成/失败后自动隐藏。
    /// 非阻塞提示,与是否有本地缓存无关——本地收藏照常可交互。
    public var isCloudSyncing: Bool { syncStatus == .syncing }

    /// 云同步不可用时仅在本地也没有收藏可展示的情况下使用整页错误态。
    public var shouldShowBlockingCloudError: Bool { cloudReturnError && roomList.isEmpty }

    /// 合并本地与云端(union,云端优先以保留新鲜直播状态;不丢离线新增)。
    /// Phase③ 接入 CKSyncEngine 后,跨设备成员合并由引擎负责,此方法保留备用。
    private func mergeLocalAndCloud(local: [LiveModel], cloud: [LiveModel]) -> [LiveModel] {
        var merged = cloud
        let cloudKeys = Set(cloud.map { AppFavoriteModel.favoriteUniqueKey(for: $0) })
        for item in local where !cloudKeys.contains(AppFavoriteModel.favoriteUniqueKey(for: item)) {
            merged.append(item)
        }
        return merged
    }

    // MARK: - Phase③ CKSyncEngine 接入

    @MainActor
    func startCloudSyncIfNeeded() async {
        guard favoriteICloudSyncEnabled else { return }
        favoriteRetryCoordinator?.startFavoriteSyncIfNeeded()
        if let bootstrap = cloudSyncBootstrap {
            await bootstrap.value
            return
        }
        let engine = syncEngine
        let generation = engine.generation
        let bootstrap = Task { @MainActor [weak self] in
            await engine.start(generation: generation)
            guard let self, !Task.isCancelled else { return }
            self.cloudSyncBootstrap = nil
            guard self.favoriteICloudSyncEnabled, engine.generation == generation else { return }
            engine.onRemoteChange = { @MainActor [weak self] in
                await self?.reloadFromLocalAfterRemoteChange(expectedEngineGeneration: generation)
            }
            if self.migrationTask == nil {
                self.migrationTask = Task { @MainActor [weak self] in
                    guard !Task.isCancelled, engine.generation == generation else {
                        if !Task.isCancelled { self?.migrationTask = nil }
                        return
                    }
                    await engine.migrateFromDefaultZoneIfNeeded()
                    if !Task.isCancelled { self?.migrationTask = nil }
                }
            }
        }
        cloudSyncBootstrap = bootstrap
        await bootstrap.value
    }

    /// 以同步结束时的最新账号状态收口 UI，避免启动时的瞬时失败覆盖后续恢复结果。
    @MainActor
    func applyCloudState(isReady: Bool, message: String, now: Date = Date()) {
        cloudKitReady = isReady
        cloudKitStateString = message
        cloudReturnError = !isReady

        if isReady {
            syncStatus = .success
            lastSyncTime = now
            lastSyncError = nil
        } else {
            syncStatus = .notLoggedIn
        }
    }

    /// 引擎拉到远端成员变更后:用本地真相刷新列表(直播状态下次刷新时更新)。
    @MainActor
    private func reloadFromLocalAfterRemoteChange(expectedCloudGeneration: UUID? = nil, expectedEngineGeneration: UInt64? = nil) async {
        let localRevision = localMembershipRevision
        _ = await localPersistenceTask?.value
        let membershipRevision = favoriteRetryCoordinator?.favoriteMembershipRevision()
        let local = await localStore.load()
        guard favoriteICloudSyncEnabled else { return }
        if let expectedEngineGeneration, expectedEngineGeneration != syncEngine.generation { return }
        if let expectedCloudGeneration {
            guard cloudMembershipGeneration == expectedCloudGeneration else { return }
        }
        guard localMembershipRevision == localRevision else { return }
        guard favoriteRetryCoordinator?.favoriteMembershipRevision() == membershipRevision else { return }
        applyMembershipSnapshot(local)
    }

    @MainActor
    public func syncOnDemandFavorites() async {
        guard favoriteICloudSyncEnabled else { return }
        // 与直播共用成员对账任务。点播刷新无需探测任何直播状态。
        if cloudMembershipTask == nil { beginCloudMembershipSync(force: true) }
        await cloudMembershipTask?.value
    }

    /// 判断自动触发的云端成员同步是否可复用近期成功结果，避免启动/切页阶段反复全量对账。
    @MainActor
    func shouldSkipAutomaticCloudMembershipSync(now: Date? = nil) -> Bool {
        guard cloudKitReady,
              syncStatus == .success,
              !cloudReturnError,
              lastCloudMembershipSyncEngineGeneration == syncEngine.generation,
              let lastCompleted = lastCloudMembershipSyncCompletedAt else {
            return false
        }
        let current = now ?? refreshNow()
        return current.timeIntervalSince(lastCompleted) < Self.automaticCloudSyncCooldown
    }

    @MainActor
    func recordCloudMembershipSyncSuccess(engineGeneration: UInt64, now: Date? = nil) {
        lastCloudMembershipSyncCompletedAt = now ?? refreshNow()
        lastCloudMembershipSyncEngineGeneration = engineGeneration
    }

    /// 全量对账仅在冷启动首次、显式手动刷新、引擎重启或距上次全量对账达到间隔（30 分钟）时执行。
    @MainActor
    func shouldRunFullReconcile(force: Bool, now: Date? = nil) -> Bool {
        if force { return true }
        guard lastFullReconcileEngineGeneration == syncEngine.generation,
              let lastFullReconcileAt else {
            return true
        }
        let current = now ?? refreshNow()
        return current.timeIntervalSince(lastFullReconcileAt) >= Self.automaticFullReconcileInterval
    }

    @MainActor
    func recordFullReconcileSuccess(engineGeneration: UInt64, now: Date? = nil) {
        lastFullReconcileAt = now ?? refreshNow()
        lastFullReconcileEngineGeneration = engineGeneration
    }

    /// CloudKit 成员同步独立运行，不占用直播状态刷新前台预算。
    @MainActor
    func beginCloudMembershipSync(force: Bool = false) {
        if !force {
            if cloudMembershipTask != nil { return }
            if shouldSkipAutomaticCloudMembershipSync() { return }
        }
        cloudMembershipTask?.cancel()

        let generation = UUID()
        cloudMembershipGeneration = generation
        let shouldShowSyncingIndicator = force || !cloudKitReady || syncStatus != .success
        if shouldShowSyncingIndicator {
            syncStatus = .syncing
        }
        cloudReturnError = false
        cloudMembershipTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.startCloudSyncIfNeeded()
            guard !Task.isCancelled, self.cloudMembershipGeneration == generation else { return }

            let state = await self.actor.getState()
            guard !Task.isCancelled, self.cloudMembershipGeneration == generation else { return }
            self.cloudKitReady = state.0
            self.cloudKitStateString = state.1

            let engineGeneration = self.syncEngine.generation
            await self.syncEngine.fetchChanges()
            guard !Task.isCancelled, self.cloudMembershipGeneration == generation else { return }
            if self.shouldRunFullReconcile(force: force) {
                await self.syncEngine.fullReconcile()
                guard !Task.isCancelled, self.cloudMembershipGeneration == generation else { return }
                self.recordFullReconcileSuccess(engineGeneration: engineGeneration)
            }

            await self.reloadFromLocalAfterRemoteChange(expectedCloudGeneration: generation, expectedEngineGeneration: engineGeneration)
            guard !Task.isCancelled, self.cloudMembershipGeneration == generation else { return }
            self.syncProgressInfo = ("", "", "", 0, 0)
            let finalState = await self.actor.getState()
            guard !Task.isCancelled, self.cloudMembershipGeneration == generation else { return }
            if self.syncEngine.hasConflictingAccount {
                self.lastCloudMembershipSyncCompletedAt = nil
                self.lastCloudMembershipSyncEngineGeneration = nil
                self.lastFullReconcileAt = nil
                self.lastFullReconcileEngineGeneration = nil
                self.applyCloudState(isReady: false, message: "收藏属于其他 iCloud 账号，请切回原账号以继续同步")
            } else {
                let completedAt = self.refreshNow()
                self.applyCloudState(isReady: finalState.0, message: finalState.1, now: completedAt)
                if finalState.0 {
                    self.recordCloudMembershipSyncSuccess(engineGeneration: engineGeneration, now: completedAt)
                } else {
                    self.lastCloudMembershipSyncCompletedAt = nil
                    self.lastCloudMembershipSyncEngineGeneration = nil
                }
            }
            self.cloudMembershipTask = nil
        }
    }
}
