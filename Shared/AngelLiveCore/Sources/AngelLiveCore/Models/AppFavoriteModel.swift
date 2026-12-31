//
//  AppFavoriteModel.swift
//  AngelLiveCore
//
//  Created by pangchong on 10/17/25.
//

import Foundation
import SwiftUI
import CloudKit
import Observation

/// iCloud同步状态
public enum CloudSyncStatus: Equatable {
    case syncing      // 正在同步
    case success      // 同步成功
    case error        // 同步错误
    case notLoggedIn  // 未登录iCloud
}

@Observable
public final class AppFavoriteModel {
    public let actor = FavoriteStateModel()
    public var groupedRoomList: [FavoriteLiveSectionModel] = []
    var displayedRooms: [LiveModel] = []
    public var roomList: [LiveModel] {
        get { displayedRooms }
        set {
            displayedRooms = newValue
            rebuildFavoriteKeys()
        }
    }
    /// 成员与直播状态分别发布。卡片可只订阅该集合。
    public private(set) var favoriteKeys: Set<String> = []
    @ObservationIgnored private(set) var membershipIdentities: [String: FavoriteIdentityKey] = [:]
    public var isLoading: Bool = false
    public var cloudKitReady: Bool = false
    public var cloudKitStateString: String = "正在检查iCloud状态"
    public var syncProgressInfo: (String, String, String, Int, Int) = ("", "", "", 0, 0)
    public var cloudReturnError = false
    public var syncStatus: CloudSyncStatus = .syncing
    public var lastSyncTime: Date?
    public var listVersion: Int = 0
    /// 插件目录版本（每次 `updateFavoriteRefreshCatalog` 变更时递增），用于驱动收藏分类切换条显隐观察。
    var catalogUpdateVersion: UInt = 0
    public private(set) var favoriteForegroundPhase: FavoriteForegroundPhase = .idle
    public private(set) var pluginRefreshPhases: [String: FavoritePluginRefreshPhase] = [:]
    /// 逐房间 freshness 是刷新内部 sidecar，不直接驱动整页 Observation。
    /// 页面若要展示单卡 freshness，应由卡片级模型订阅，不能让 100+ 条回写重算整页。
    @ObservationIgnored public internal(set) var favoriteStatusFreshness: [String: FavoriteStatusFreshness] = [:]
    public private(set) var lastFavoriteRefreshSummary: FavoriteRefreshSummary?
    public private(set) var lastFavoriteRefreshTime: Date?
    public private(set) var currentFavoriteGenerationID: UUID?
    /// 最近一次刷新中由「非直播」变为「正在直播」的主播数量（用于 iOS 刷新完成彩蛋等状态反馈）。
    public private(set) var lastRefreshNewlyLiveCount: Int = 0
    /// 当前正在执行单平台局部刷新的插件 ID 集合。
    public private(set) var refreshingPluginIds: Set<String> = []
    /// 当前正在执行单房轻量刷新的房间 key 集合。
    public private(set) var refreshingRoomKeys: Set<String> = []

    /// 是否有原本未播的主播在最近一次刷新中变为正在直播。
    public var hasNewlyLiveRoomsFromLastRefresh: Bool {
        lastRefreshNewlyLiveCount > 0
    }

    /// 房间级 freshness 冷却（5 分钟 / 300 秒）。
    public static let roomFreshnessTTL: TimeInterval = 300
    /// 收藏列表进入陈旧提示态的时间阈值（5 分钟 / 300 秒）。
    public static let staleIndicatorThreshold: TimeInterval = 300
    /// 收藏是否启用 iCloud 同步。关闭 = 纯本地(服务「只有一台设备」的用户)。默认开启,保留既有行为。
    private var syncPreferenceEnabled: Bool
    @MainActor public var favoriteICloudSyncEnabled: Bool {
        get { syncPreferenceEnabled }
        set {
            guard syncPreferenceEnabled != newValue else { return }
            syncPreferenceEnabled = newValue
            defaults.set(newValue, forKey: Keys.favoriteICloudSyncEnabled)
            favoriteRetryCoordinator?.setFavoriteRetriesEnabled(newValue)
            if !newValue {
                syncEngine.stop()
                cloudMembershipGeneration = nil
                cloudMembershipTask?.cancel()
                cloudMembershipTask = nil
                lastCloudMembershipSyncCompletedAt = nil
                lastCloudMembershipSyncEngineGeneration = nil
                lastFullReconcileAt = nil
                lastFullReconcileEngineGeneration = nil
                cloudSyncBootstrap?.cancel()
                cloudSyncBootstrap = nil
                migrationTask?.cancel()
                migrationTask = nil
                cloudKitReady = false
                cloudReturnError = false
                lastSyncError = nil
                syncStatus = .success
                cloudKitStateString = "iCloud 同步已关闭(仅本地)"
            }
        }
    }
    /// 最近一次收藏「云端同步」的错误(本地操作不受其影响)。非阻塞,供页面展示。
    public var lastSyncError: SyncError?

    @ObservationIgnored private let refreshSession: FavoriteRefreshSession
    @ObservationIgnored var favoriteRefreshStartTask: Task<FavoriteRefreshHandle?, Never>?
    @ObservationIgnored var automaticFavoriteSyncTask: Task<Void, Never>?
    @ObservationIgnored var manualFavoriteSyncTask: Task<Void, Never>?
    @ObservationIgnored var favoriteCatalogRevision: UInt = 0
    @ObservationIgnored var favoriteCatalogSnapshot: Set<SandboxPluginMetadata>?
    @ObservationIgnored private(set) var refreshedCatalogRevision: UInt?
    @ObservationIgnored var refreshedRoomKeys: Set<String>?
    @ObservationIgnored let refreshNow: @MainActor () -> Date
    @ObservationIgnored private var refreshEventTask: Task<Void, Never>?
    @ObservationIgnored private(set) var activeFavoriteRefreshGenerationID: UUID?
    @ObservationIgnored private(set) var activeFavoriteForegroundCompletion: Task<Void, Never>?
    @ObservationIgnored var patchFlushTask: Task<Void, Never>?
    @ObservationIgnored var patchPersistenceTask: Task<Void, Never>?
    @ObservationIgnored var localPersistenceTask: Task<Bool, Never>?
    @ObservationIgnored var membershipEdit: Task<Void, Never>?
    @ObservationIgnored var localMembershipRevision: UInt64 = 0
    @ObservationIgnored var localMembershipRevisionByKey: [String: UInt64] = [:]
    @ObservationIgnored var pendingRoomPatches: [String: LiveModel] = [:]
    @ObservationIgnored var hasFlushedFirstRoomPatch = false
    @ObservationIgnored var favoriteLastConfirmedAt: [String: Date] = [:]
    @ObservationIgnored var favoriteLastRefreshedAt: [String: Date] = [:]
    @ObservationIgnored private var preRefreshLiveStatesByKey: [String: String?] = [:]
    @ObservationIgnored private var generationNewlyLiveKeys: Set<String> = []
    @ObservationIgnored private var inFlightSingleRoomRefreshes: [String: Task<FavoriteRoomRefreshResult, Never>] = [:]
    @ObservationIgnored private var inFlightPluginRefreshes: [String: Task<Int, Never>] = [:]
    @ObservationIgnored private let refreshStrategyProvider: @MainActor () -> RefreshStrategy
    @ObservationIgnored var activePluginIDsByRoomKey: [String: String] = [:]
    @ObservationIgnored var favoriteIdentityKeysByLiveType: [String: FavoriteIdentityKey] = [:]
    @ObservationIgnored private var latestPluginRefreshPhases: [String: FavoritePluginRefreshPhase] = [:]
    @ObservationIgnored var cloudMembershipTask: Task<Void, Never>?
    @ObservationIgnored var cloudMembershipGeneration: UUID?
    @ObservationIgnored var lastCloudMembershipSyncCompletedAt: Date?
    @ObservationIgnored var lastCloudMembershipSyncEngineGeneration: UInt64?
    @ObservationIgnored var lastFullReconcileAt: Date?
    @ObservationIgnored var lastFullReconcileEngineGeneration: UInt64?
    static let automaticCloudSyncCooldown: TimeInterval = 60
    static let automaticFullReconcileInterval: TimeInterval = 1_800

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let localStore: FavoriteLocalStore
    @ObservationIgnored let syncEngine: FavoriteSyncEngine
    @ObservationIgnored private let injectedRetryCoordinator: PersistentSyncRetryCoordinator?
    @ObservationIgnored let contentCategoryResolver: @Sendable (LiveModel) -> FavoriteContentCategory
    @ObservationIgnored let installedContentCategoryResolver: @Sendable (LiveType) -> FavoriteContentCategory?
    var catalogCapabilities: OnDemandCapabilities?

    @ObservationIgnored var cloudSyncBootstrap: Task<Void, Never>?
    @ObservationIgnored var migrationTask: Task<Void, Never>?

    @MainActor var favoriteRetryCoordinator: PersistentSyncRetryCoordinator? {
        if let injectedRetryCoordinator { return injectedRetryCoordinator }
        return syncEngine === FavoriteSyncEngine.shared ? .shared : nil
    }

    private enum Keys {
        static let favoriteICloudSyncEnabled = "AppFavoriteModel.favoriteICloudSyncEnabled"
    }

    static func storedFavoriteSyncEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: Keys.favoriteICloudSyncEnabled) == nil
            || defaults.bool(forKey: Keys.favoriteICloudSyncEnabled)
    }

    public convenience init(
        refreshSession: FavoriteRefreshSession = FavoriteRefreshSession(),
        refreshNow: @escaping @MainActor () -> Date = { Date() },
        defaults: UserDefaults = .standard,
        refreshStrategyProvider: @escaping @MainActor () -> RefreshStrategy = { GeneralSettingModel().refreshStrategy }
    ) {
        self.init(
            refreshSession: refreshSession,
            refreshNow: refreshNow,
            defaults: defaults,
            localStore: .shared,
            refreshStrategyProvider: refreshStrategyProvider
        )
    }

    init(
        refreshSession: FavoriteRefreshSession = FavoriteRefreshSession(),
        refreshNow: @escaping @MainActor () -> Date = { Date() },
        defaults: UserDefaults,
        localStore: FavoriteLocalStore,
        syncEngine: FavoriteSyncEngine? = nil,
        retryCoordinator: PersistentSyncRetryCoordinator? = nil,
        refreshStrategyProvider: @escaping @MainActor () -> RefreshStrategy = { GeneralSettingModel().refreshStrategy },
        contentCategoryResolver: @escaping @Sendable (LiveModel) -> FavoriteContentCategory = {
            PlatformHostBehavior.resolvedContentCategory(for: $0)
        },
        installedContentCategoryResolver: @escaping @Sendable (LiveType) -> FavoriteContentCategory? = {
            PlatformHostBehavior.installedPluginContentCategory(for: $0)
        }
    ) {
        self.defaults = defaults
        self.localStore = localStore
        self.syncEngine = syncEngine ?? (localStore === FavoriteLocalStore.shared ? .shared : FavoriteSyncEngine(localStore: localStore))
        self.injectedRetryCoordinator = retryCoordinator
        self.refreshSession = refreshSession
        self.refreshNow = refreshNow
        self.refreshStrategyProvider = refreshStrategyProvider
        self.contentCategoryResolver = contentCategoryResolver
        self.installedContentCategoryResolver = installedContentCategoryResolver
        self.syncPreferenceEnabled = Self.storedFavoriteSyncEnabled(in: defaults)
    }

    @MainActor
    public var currentRefreshStrategy: RefreshStrategy {
        refreshStrategyProvider()
    }

    func rebuildFavoriteKeys() {
        let identities = Self.identityKeys(for: displayedRooms, startingWith: favoriteIdentityKeysByLiveType)
        var keys: Set<String> = []
        keys.reserveCapacity(displayedRooms.count)
        for room in displayedRooms {
            let source = room.liveType.rawValue
            let identity = identities[source] ?? .roomId
            keys.insert(Self.favoriteUniqueKey(for: room, identityKey: identity))
        }
        membershipIdentities = identities
        if keys != favoriteKeys { favoriteKeys = keys }
    }

    // MARK: - 刷新会话与事件

    @MainActor
    func startFavoriteRefresh(
        members: [LiveModel],
        allMembers: [LiveModel]? = nil,
        allLiveMembers: [LiveModel]? = nil,
        trigger: FavoriteRefreshTrigger,
        catalogRevision: UInt,
        incremental: Bool = false,
        preservesRefreshTimestamp: Bool = false
    ) async -> FavoriteRefreshHandle? {
        guard !members.isEmpty else {
            refreshEventTask?.cancel()
            await refreshSession.cancel()
            activeFavoriteRefreshGenerationID = nil
            activeFavoriteForegroundCompletion = nil
            currentFavoriteGenerationID = nil
            favoriteForegroundPhase = .idle
            pluginRefreshPhases = [:]
            refreshedRoomKeys = []
            refreshedCatalogRevision = catalogRevision
            lastFavoriteRefreshTime = refreshNow()
            lastRefreshNewlyLiveCount = 0
            if (allMembers ?? []).isEmpty {
                applyRoomList([])
            }
            return nil
        }

        refreshEventTask?.cancel()
        patchFlushTask?.cancel()
        patchFlushTask = nil
        pendingRoomPatches.removeAll(keepingCapacity: true)
        hasFlushedFirstRoomPatch = false
        preRefreshLiveStatesByKey = Dictionary(
            roomList.map { (favoriteKey(for: $0), $0.liveState) },
            uniquingKeysWith: { first, _ in first }
        )
        generationNewlyLiveKeys.removeAll(keepingCapacity: true)
        if !incremental {
            lastRefreshNewlyLiveCount = 0
        }

        let handle = await refreshSession.start(members: members, trigger: trigger)
        if incremental, let previous = refreshedRoomKeys {
            let currentSet = Set((allLiveMembers ?? members).map { favoriteKey(for: $0) })
            refreshedRoomKeys = previous.intersection(currentSet).union(handle.roomKeys)
        } else {
            refreshedRoomKeys = Set(handle.roomKeys)
        }
        refreshedCatalogRevision = catalogRevision
        activeFavoriteRefreshGenerationID = handle.generationID
        activeFavoriteForegroundCompletion = handle.foregroundCompletion
        currentFavoriteGenerationID = handle.generationID
        favoriteForegroundPhase = .refreshing(generationID: handle.generationID)
        lastFavoriteRefreshSummary = nil
        activePluginIDsByRoomKey = handle.pluginIDsByRoomKey
        let mergedIdentityKeys = incremental
            ? favoriteIdentityKeysByLiveType.merging(handle.identityKeysByLiveType) { _, new in new }
            : handle.identityKeysByLiveType
        if favoriteIdentityKeysByLiveType != mergedIdentityKeys {
            favoriteIdentityKeysByLiveType = mergedIdentityKeys
            rebuildFavoriteKeys()
        }

        var nextFreshness = favoriteStatusFreshness
        for key in handle.roomKeys {
            switch nextFreshness[key] {
            case .fresh(let date): favoriteLastConfirmedAt[key] = date
            case .stale(_, let date): favoriteLastConfirmedAt[key] = date
            case .refreshing, .none: break
            }
            nextFreshness[key] = .refreshing
        }
        favoriteStatusFreshness = nextFreshness
        latestPluginRefreshPhases = handle.pluginTotals.mapValues { .pending(completed: 0, total: $0) }
        // 一次发布初始插件状态，禁止逐房间初始化触发 Observation 风暴。
        pluginRefreshPhases = latestPluginRefreshPhases

        let events = handle.events
        let generationID = handle.generationID
        refreshEventTask = Task { @MainActor [weak self] in
            for await event in events {
                guard let self else { return }
                guard !Task.isCancelled else { break }
                await self.consumeFavoriteRefreshEvent(event, preservesRefreshTimestamp: preservesRefreshTimestamp)
            }
            guard let self,
                  self.activeFavoriteRefreshGenerationID == generationID else { return }
            self.activeFavoriteRefreshGenerationID = nil
            self.activeFavoriteForegroundCompletion = nil
            // 取消只结束事件流，没有 foregroundFinished / completed，不能留下刷新态或伪造成功时间。
            if self.lastFavoriteRefreshSummary == nil {
                self.favoriteForegroundPhase = .idle
                self.currentFavoriteGenerationID = nil
                self.pluginRefreshPhases = [:]
                self.favoriteStatusFreshness = self.favoriteStatusFreshness.filter { $0.value != .refreshing }
                self.patchFlushTask?.cancel()
                self.patchFlushTask = nil
                self.pendingRoomPatches.removeAll(keepingCapacity: true)
            }
        }
        return handle
    }

    @MainActor
    private func consumeFavoriteRefreshEvent(_ event: FavoriteRefreshEvent, preservesRefreshTimestamp: Bool = false) async {
        guard event.generationID == currentFavoriteGenerationID else {
            Logger.debug(
                "[FavoriteRefresh] dropped stale generation=\(event.generationID)",
                category: .favorite
            )
            return
        }

        switch event {
        case .started:
            break

        case .roomUpdated(_, let oldKey, let room):
            pendingRoomPatches[oldKey] = room
            let updatedAt = refreshNow()
            favoriteLastConfirmedAt[oldKey] = updatedAt
            favoriteLastRefreshedAt[oldKey] = updatedAt
            favoriteStatusFreshness[oldKey] = .fresh(updatedAt: updatedAt)
            if let previousState = preRefreshLiveStatesByKey[oldKey],
               previousState != LiveState.live.rawValue,
               room.liveState == LiveState.live.rawValue {
                generationNewlyLiveKeys.insert(oldKey)
                lastRefreshNewlyLiveCount = generationNewlyLiveKeys.count
            }
            if let pluginId = activePluginIDsByRoomKey[oldKey],
               case .pending(let completed, let total) = latestPluginRefreshPhases[pluginId] {
                latestPluginRefreshPhases[pluginId] = .reachable(completed: completed, total: total)
            }
            schedulePatchFlush(generationID: event.generationID)

        case .roomStale(_, let key, let reason):
            let lastUpdatedAt = favoriteLastConfirmedAt[key]
            favoriteLastRefreshedAt[key] = refreshNow()
            favoriteStatusFreshness[key] = .stale(reason: reason, lastUpdatedAt: lastUpdatedAt)

        case .pluginProgress(_, let pluginId, let completed, let total):
            if case .unavailable = latestPluginRefreshPhases[pluginId] { break }
            if case .reachable = latestPluginRefreshPhases[pluginId] {
                latestPluginRefreshPhases[pluginId] = .reachable(completed: completed, total: total)
            } else {
                latestPluginRefreshPhases[pluginId] = .pending(completed: completed, total: total)
            }

        case .pluginUnavailable(_, let pluginId, let skipped):
            let total = pluginTotal(pluginId: pluginId)
            latestPluginRefreshPhases[pluginId] = .unavailable(skipped: skipped, total: total)
            // 保留结构化状态供诊断与测试；宿主只展示前台 loading，不产生失败提示。
            pluginRefreshPhases[pluginId] = latestPluginRefreshPhases[pluginId]

        case .foregroundFinished(_, let pendingPluginIds):
            // 页面预算结束时才发布一次精确插件进度。
            pluginRefreshPhases = latestPluginRefreshPhases
            favoriteForegroundPhase = .finished(
                generationID: event.generationID,
                pendingPluginIds: pendingPluginIds
            )
            if !preservesRefreshTimestamp || lastFavoriteRefreshTime == nil {
                lastFavoriteRefreshTime = refreshNow()
            }

        case .completed(_, let summary):
            patchFlushTask?.cancel()
            patchFlushTask = nil
            await flushRoomPatches(generationID: event.generationID)
            guard event.generationID == currentFavoriteGenerationID else { return }
            for plugin in summary.plugins {
                if case .unavailable = latestPluginRefreshPhases[plugin.pluginId] {
                    latestPluginRefreshPhases[plugin.pluginId] = .unavailable(
                        skipped: plugin.skipped,
                        total: plugin.total
                    )
                } else {
                    latestPluginRefreshPhases[plugin.pluginId] = .completed(
                        success: plugin.success,
                        failure: plugin.failure,
                        skipped: plugin.skipped
                    )
                }
            }
            pluginRefreshPhases = latestPluginRefreshPhases
            favoriteForegroundPhase = .finished(
                generationID: event.generationID,
                pendingPluginIds: []
            )
            lastFavoriteRefreshSummary = summary
            if !preservesRefreshTimestamp || lastFavoriteRefreshTime == nil {
                lastFavoriteRefreshTime = refreshNow()
            }
        }
    }

    private func pluginTotal(pluginId: String) -> Int {
        switch latestPluginRefreshPhases[pluginId] {
        case .pending(_, let total), .reachable(_, let total), .unavailable(_, let total): total
        case .completed(let success, let failure, let skipped): success + failure + skipped
        case .none: 0
        }
    }

    // MARK: - 单房与分组刷新

    /// 单房轻量刷新：不取消全量会话，不触发骨架屏，返回该房状态变化。
    @MainActor
    @discardableResult
    public func refreshRoom(_ room: LiveModel) async -> FavoriteRoomRefreshResult {
        let initialKey = favoriteKey(for: room)
        let target = roomList.first(where: { favoriteKey(for: $0) == initialKey }) ?? room
        if contentCategoryResolver(target).isOnDemand {
            return FavoriteRoomRefreshResult(
                roomKey: initialKey,
                previousLiveState: target.liveState,
                updatedRoom: target,
                didBecomeLive: false,
                didChangeState: false,
                succeeded: true
            )
        }
        if let existing = inFlightSingleRoomRefreshes[initialKey] {
            return await existing.value
        }

        let task = Task { @MainActor [weak self] () -> FavoriteRoomRefreshResult in
            guard let self else {
                return FavoriteRoomRefreshResult(
                    roomKey: initialKey,
                    previousLiveState: room.liveState,
                    updatedRoom: room,
                    didBecomeLive: false,
                    didChangeState: false,
                    succeeded: false
                )
            }
            defer {
                self.inFlightSingleRoomRefreshes.removeValue(forKey: initialKey)
                self.refreshingRoomKeys.remove(initialKey)
            }

            let targetRoom = self.roomList.first(where: { self.favoriteKey(for: $0) == initialKey }) ?? room
            let previousState = targetRoom.liveState
            self.refreshingRoomKeys.insert(initialKey)
            self.favoriteStatusFreshness[initialKey] = .refreshing

            let outcome = await self.refreshSession.fetchSingleRoom(targetRoom)
            let now = self.refreshNow()

            switch outcome.result {
            case .success(let fetched):
                let applied = self.applyScopedRoomUpdates([
                    (oldKey: outcome.oldKey, identityKey: outcome.identityKey, room: fetched)
                ], updatedAt: now)
                let finalRoom = applied.first ?? fetched
                let finalKey = self.favoriteKey(for: finalRoom)
                let didBecomeLive = previousState != LiveState.live.rawValue
                    && finalRoom.liveState == LiveState.live.rawValue
                let didChangeState = previousState != finalRoom.liveState
                return FavoriteRoomRefreshResult(
                    roomKey: finalKey,
                    previousLiveState: previousState,
                    updatedRoom: finalRoom,
                    didBecomeLive: didBecomeLive,
                    didChangeState: didChangeState,
                    succeeded: true
                )

            case .failure(let failure):
                let lastUpdatedAt = self.favoriteLastConfirmedAt[initialKey]
                self.favoriteStatusFreshness[initialKey] = .stale(
                    reason: failure.kind,
                    lastUpdatedAt: lastUpdatedAt
                )
                return FavoriteRoomRefreshResult(
                    roomKey: initialKey,
                    previousLiveState: previousState,
                    updatedRoom: targetRoom,
                    didBecomeLive: false,
                    didChangeState: false,
                    succeeded: false
                )
            }
        }
        inFlightSingleRoomRefreshes[initialKey] = task
        return await task.value
    }

    /// 退出播放页时的单房微刷入口：平衡/自动档仅微刷刚退出直播房间（若已收藏），点播/短剧与仅手动档不发网。
    @MainActor
    @discardableResult
    public func refreshRoomAfterPlaybackExit(_ room: LiveModel) async -> FavoriteRoomRefreshResult? {
        guard contentCategoryResolver(room) == .live else { return nil }
        guard currentRefreshStrategy.allowsPlaybackExitRoomRefresh else { return nil }
        guard isFavorited(room: room) || roomList.contains(where: { Self.isSameStreamer($0, room) }) else {
            return nil
        }
        return await refreshRoom(room)
    }

    /// 按平台分组局部刷新：仅刷指定插件（或 liveType rawValue）下的直播收藏房间，返回新开播数量。
    @MainActor
    @discardableResult
    public func refreshPlugin(_ pluginId: String) async -> Int {
        let trimmed = pluginId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        if let existing = inFlightPluginRefreshes[trimmed] {
            return await existing.value
        }

        let task = Task { @MainActor [weak self] () -> Int in
            guard let self else { return 0 }
            defer {
                self.inFlightPluginRefreshes.removeValue(forKey: trimmed)
                self.refreshingPluginIds.remove(trimmed)
            }

            self.refreshingPluginIds.insert(trimmed)
            let snapshot = self.liveRoomList
            let previousStates = Dictionary(
                snapshot.map { (self.favoriteKey(for: $0), $0.liveState) },
                uniquingKeysWith: { first, _ in first }
            )
            let outcomes = await self.refreshSession.fetchRoomsForPlugin(
                members: snapshot,
                targetPluginId: trimmed
            )
            guard !outcomes.isEmpty else { return 0 }

            let now = self.refreshNow()
            var successfulUpdates: [(oldKey: String, identityKey: FavoriteIdentityKey, room: LiveModel)] = []
            var newlyLiveCount = 0

            for entry in outcomes {
                switch entry.result {
                case .success(let refreshed):
                    successfulUpdates.append((entry.oldKey, entry.identityKey, refreshed))
                    if let prev = previousStates[entry.oldKey],
                       prev != LiveState.live.rawValue,
                       refreshed.liveState == LiveState.live.rawValue {
                        newlyLiveCount += 1
                    }
                case .failure(let failure):
                    let lastConfirmed = self.favoriteLastConfirmedAt[entry.oldKey]
                    self.favoriteStatusFreshness[entry.oldKey] = .stale(
                        reason: failure.kind,
                        lastUpdatedAt: lastConfirmed
                    )
                }
            }

            if !successfulUpdates.isEmpty {
                _ = self.applyScopedRoomUpdates(successfulUpdates, updatedAt: now)
            }
            self.lastRefreshNewlyLiveCount = newlyLiveCount
            return newlyLiveCount
        }
        inFlightPluginRefreshes[trimmed] = task
        return await task.value
    }
}
