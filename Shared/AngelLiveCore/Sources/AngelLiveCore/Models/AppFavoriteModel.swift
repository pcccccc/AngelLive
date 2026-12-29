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
    private var displayedRooms: [LiveModel] = []
    public var roomList: [LiveModel] {
        get { displayedRooms }
        set {
            displayedRooms = newValue
            rebuildFavoriteKeys()
        }
    }
    /// 成员与直播状态分别发布。卡片可只订阅该集合。
    public private(set) var favoriteKeys: Set<String> = []
    @ObservationIgnored private var membershipIdentities: [String: FavoriteIdentityKey] = [:]
    public var isLoading: Bool = false
    public var cloudKitReady: Bool = false
    public var cloudKitStateString: String = "正在检查iCloud状态"
    public var syncProgressInfo: (String, String, String, Int, Int) = ("", "", "", 0, 0)
    public var cloudReturnError = false
    public var syncStatus: CloudSyncStatus = .syncing
    public var lastSyncTime: Date?
    public var listVersion: Int = 0
    /// 插件目录版本（每次 `updateFavoriteRefreshCatalog` 变更时递增），用于驱动收藏分类切换条显隐观察。
    private var catalogUpdateVersion: UInt = 0
    public private(set) var favoriteForegroundPhase: FavoriteForegroundPhase = .idle
    public private(set) var pluginRefreshPhases: [String: FavoritePluginRefreshPhase] = [:]
    /// 逐房间 freshness 是刷新内部 sidecar，不直接驱动整页 Observation。
    /// 页面若要展示单卡 freshness，应由卡片级模型订阅，不能让 100+ 条回写重算整页。
    @ObservationIgnored public private(set) var favoriteStatusFreshness: [String: FavoriteStatusFreshness] = [:]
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

    /// 云同步不可用时仅在本地也没有收藏可展示的情况下使用整页错误态。
    public var shouldShowBlockingCloudError: Bool { cloudReturnError && roomList.isEmpty }

    @ObservationIgnored private let refreshSession: FavoriteRefreshSession
    @ObservationIgnored private var favoriteRefreshStartTask: Task<FavoriteRefreshHandle?, Never>?
    @ObservationIgnored private var automaticFavoriteSyncTask: Task<Void, Never>?
    @ObservationIgnored private var manualFavoriteSyncTask: Task<Void, Never>?
    @ObservationIgnored private var favoriteCatalogRevision: UInt = 0
    @ObservationIgnored private var favoriteCatalogSnapshot: Set<SandboxPluginMetadata>?
    @ObservationIgnored private var refreshedCatalogRevision: UInt?
    @ObservationIgnored private var refreshedRoomKeys: Set<String>?
    @ObservationIgnored private let refreshNow: @MainActor () -> Date
    @ObservationIgnored private var refreshEventTask: Task<Void, Never>?
    @ObservationIgnored private var activeFavoriteRefreshGenerationID: UUID?
    @ObservationIgnored private var activeFavoriteForegroundCompletion: Task<Void, Never>?
    @ObservationIgnored private var patchFlushTask: Task<Void, Never>?
    @ObservationIgnored private var patchPersistenceTask: Task<Void, Never>?
    @ObservationIgnored private var localPersistenceTask: Task<Bool, Never>?
    @ObservationIgnored private var membershipEdit: Task<Void, Never>?
    @ObservationIgnored private var localMembershipRevision: UInt64 = 0
    @ObservationIgnored private var localMembershipRevisionByKey: [String: UInt64] = [:]
    @ObservationIgnored private var pendingRoomPatches: [String: LiveModel] = [:]
    @ObservationIgnored private var hasFlushedFirstRoomPatch = false
    @ObservationIgnored private var favoriteLastConfirmedAt: [String: Date] = [:]
    @ObservationIgnored private var favoriteLastRefreshedAt: [String: Date] = [:]
    @ObservationIgnored private var preRefreshLiveStatesByKey: [String: String?] = [:]
    @ObservationIgnored private var generationNewlyLiveKeys: Set<String> = []
    @ObservationIgnored private var inFlightSingleRoomRefreshes: [String: Task<FavoriteRoomRefreshResult, Never>] = [:]
    @ObservationIgnored private var inFlightPluginRefreshes: [String: Task<Int, Never>] = [:]
    @ObservationIgnored private let refreshStrategyProvider: @MainActor () -> RefreshStrategy
    @ObservationIgnored private var activePluginIDsByRoomKey: [String: String] = [:]
    @ObservationIgnored private var favoriteIdentityKeysByLiveType: [String: FavoriteIdentityKey] = [:]
    @ObservationIgnored private var latestPluginRefreshPhases: [String: FavoritePluginRefreshPhase] = [:]
    @ObservationIgnored private var cloudMembershipTask: Task<Void, Never>?
    @ObservationIgnored private var cloudMembershipGeneration: UUID?
    @ObservationIgnored private var lastCloudMembershipSyncCompletedAt: Date?
    @ObservationIgnored private var lastCloudMembershipSyncEngineGeneration: UInt64?
    @ObservationIgnored private var lastFullReconcileAt: Date?
    @ObservationIgnored private var lastFullReconcileEngineGeneration: UInt64?
    static let automaticCloudSyncCooldown: TimeInterval = 60
    static let automaticFullReconcileInterval: TimeInterval = 1_800

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let localStore: FavoriteLocalStore
    @ObservationIgnored private let syncEngine: FavoriteSyncEngine
    @ObservationIgnored private let injectedRetryCoordinator: PersistentSyncRetryCoordinator?
    @ObservationIgnored private let contentCategoryResolver: @Sendable (LiveModel) -> FavoriteContentCategory
    @ObservationIgnored private let installedContentCategoryResolver: @Sendable (LiveType) -> FavoriteContentCategory?
    private var catalogCapabilities: OnDemandCapabilities?

    @MainActor private var favoriteRetryCoordinator: PersistentSyncRetryCoordinator? {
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

    private func liveMembers(in members: [LiveModel]) -> [LiveModel] {
        members.filter { contentCategoryResolver($0) == .live }
    }

    @MainActor
    public var currentRefreshStrategy: RefreshStrategy {
        refreshStrategyProvider()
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

    private func rebuildFavoriteKeys() {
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

    // MARK: - Phase② 本地存储(本地优先)

    /// Serialize local edits, preserving any remote membership changes already committed by the store.
    @MainActor
    @discardableResult
    private func enqueueLocalEdit(_ edit: @escaping @Sendable (inout [LiveModel]) -> Bool) async -> Bool {
        let previous = localPersistenceTask
        let task = Task { [localStore] in
            _ = await previous?.value
            return await localStore.editRooms(edit)
        }
        localPersistenceTask = task
        return await task.value
    }

    @MainActor
    private func persistRefreshAndWait(_ rooms: [LiveModel], changes: [FavoriteIdentityChange] = []) async {
        var replacements = Dictionary(rooms.map { (favoriteKey(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
        for change in changes { replacements[change.oldKey] = change.newRoom }
        let keysByType = favoriteIdentityKeysByLiveType
        await enqueueLocalEdit { [replacements] stored in
            for index in stored.indices {
                let room = stored[index]
                let identity = keysByType[room.liveType.rawValue] ?? PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
                let key = Self.favoriteUniqueKey(for: room, identityKey: identity)
                guard let refreshed = replacements[key] else { continue }
                if (room.identityUpdatedAt ?? .distantPast) > (refreshed.identityUpdatedAt ?? .distantPast) {
                    stored[index].liveState = refreshed.liveState
                } else {
                    stored[index] = refreshed
                }
            }
            return true
        }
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
    private func applyRoomList(_ rooms: [LiveModel], membershipChanged: Bool = true) {
        let sorted = Self.sortedForDisplay(rooms, prioritizePinnedLive: prioritizesPinnedLive)
        let style = AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) ?? .liveState
        displayedRooms = sorted
        if membershipChanged { rebuildFavoriteKeys() }
        groupedRoomList = liveMembers(in: sorted).groupedBySections(style: style)
        listVersion &+= 1
    }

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

    @ObservationIgnored private var cloudSyncBootstrap: Task<Void, Never>?
    @ObservationIgnored private var migrationTask: Task<Void, Never>?

    @MainActor
    private func startCloudSyncIfNeeded() async {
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
    private func startFavoriteRefresh(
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

    @MainActor
    private func schedulePatchFlush(generationID: UUID) {
        guard patchFlushTask == nil else { return }
        let delay: Duration = hasFlushedFirstRoomPatch ? .milliseconds(750) : .milliseconds(150)
        patchFlushTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self else { return }
            self.patchFlushTask = nil
            await self.flushRoomPatches(generationID: generationID)
        }
    }

    @MainActor
    private func flushRoomPatches(generationID: UUID) async {
        guard generationID == currentFavoriteGenerationID,
              !pendingRoomPatches.isEmpty else { return }
        let patches = pendingRoomPatches
        pendingRoomPatches.removeAll(keepingCapacity: true)
        var updated = roomList
        var identityChanges: [FavoriteIdentityChange] = []
        // 必须固定使用本批补丁应用前的 oldKey 索引。若前一条补丁 re-key 后改写索引，
        // 其 newKey 可能恰好等于后一条的 oldKey，导致补丁写入错误成员槽位。
        let indexByKey = Dictionary(
            updated.indices.map { (favoriteKey(for: updated[$0]), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var identities = FavoriteIdentityIndex(updated)
        var didApplyPatch = false
        var keysChanged = false

        for (oldKey, incoming) in patches {
            guard let index = indexByKey[oldKey] else { continue }
            let old = updated[index]
            let identityKey = favoriteIdentityKeysByLiveType[old.liveType.rawValue]
                ?? .roomId
            identities.remove(old)
            var replacement = AppFavoriteModel.mergingRefreshIdentity(
                old: old,
                incoming: incoming,
                identityKey: identityKey,
                conflicts: identities.contains
            )
            identities.insert(replacement)
            if AppFavoriteModel.favoriteIdentityChanged(
                old: old,
                new: replacement,
                identityKey: identityKey
            ) {
                replacement.identityUpdatedAt = Date()
                identityChanges.append(FavoriteIdentityChange(oldKey: oldKey, newRoom: replacement))
            }
            updated[index] = replacement
            didApplyPatch = true

            let newKey = AppFavoriteModel.favoriteUniqueKey(
                for: replacement,
                identityKey: identityKey
            )
            if newKey != oldKey {
                keysChanged = true
                refreshedRoomKeys?.remove(oldKey)
                refreshedRoomKeys?.insert(newKey)
            }
            let freshness = favoriteStatusFreshness.removeValue(forKey: oldKey)
                ?? .fresh(updatedAt: refreshNow())
            favoriteStatusFreshness[newKey] = freshness
            if let lastConfirmed = favoriteLastConfirmedAt.removeValue(forKey: oldKey) {
                favoriteLastConfirmedAt[newKey] = lastConfirmed
            }
            if let lastRefreshed = favoriteLastRefreshedAt.removeValue(forKey: oldKey) {
                favoriteLastRefreshedAt[newKey] = lastRefreshed
            }
            if let pluginId = activePluginIDsByRoomKey.removeValue(forKey: oldKey) {
                activePluginIDsByRoomKey[newKey] = pluginId
            }
        }

        guard didApplyPatch else { return }
        hasFlushedFirstRoomPatch = true
        // 刷新只更新已有槽位，不拥有成员增删，也不能借身份碰撞折叠收藏。
        applyRoomList(updated, membershipChanged: keysChanged)

        let guardedIdentityChanges = identityChanges.map { change in
            let newKey = favoriteKey(for: change.newRoom)
            let keys = Set([change.oldKey, newKey])
            let revisions = Dictionary(uniqueKeysWithValues: keys.map { key in
                (key, nextLocalMembershipRevision(for: key))
            })
            return (change: change, newKey: newKey, revisions: revisions)
        }
        if !guardedIdentityChanges.isEmpty {
            // Identity re-key is a membership mutation even when cloud sync is off.
            // It must invalidate remote snapshots captured with the old stable key.
            localMembershipRevision &+= 1
        }
        guard !guardedIdentityChanges.isEmpty else {
            schedulePatchPersistence()
            return
        }
        // 身份回写必须先把新 key 落入本地真相；普通直播状态则走下方防抖持久化。
        patchPersistenceTask?.cancel()
        patchPersistenceTask = nil
        await persistRefreshAndWait(roomList, changes: identityChanges)
        guard favoriteICloudSyncEnabled else { return }
        await startCloudSyncIfNeeded()
        let currentByKey = Dictionary(roomList.map { (favoriteKey(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
        for pending in guardedIdentityChanges {
            guard pending.revisions.allSatisfy({ localMembershipRevisionByKey[$0.key] == $0.value }),
                  let current = currentByKey[pending.newKey],
                  Self.hasSameFavoriteIdentity(current, pending.change.newRoom) else {
                continue
            }
            syncEngine.enqueueIdentityMetadataRefresh(
                oldKey: pending.change.oldKey,
                room: current
            )
        }
    }

    @MainActor
    private func schedulePatchPersistence() {
        patchPersistenceTask?.cancel()
        patchPersistenceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
            guard let self else { return }
            let snapshot = self.roomList
            self.patchPersistenceTask = nil
            await self.persistRefreshAndWait(snapshot)
        }
    }

    private func pluginTotal(pluginId: String) -> Int {
        switch latestPluginRefreshPhases[pluginId] {
        case .pending(_, let total), .reachable(_, let total), .unavailable(_, let total): total
        case .completed(let success, let failure, let skipped): success + failure + skipped
        case .none: 0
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

    @MainActor
    private func applyScopedRoomUpdates(
        _ updates: [(oldKey: String, identityKey: FavoriteIdentityKey, room: LiveModel)],
        updatedAt: Date
    ) -> [LiveModel] {
        guard !updates.isEmpty else { return [] }
        var updatedList = roomList
        let indexByKey = Dictionary(
            updatedList.indices.map { (favoriteKey(for: updatedList[$0]), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var identities = FavoriteIdentityIndex(updatedList)
        var didModifyList = false
        var keysChanged = false
        var appliedRooms: [LiveModel] = []

        for item in updates {
            favoriteIdentityKeysByLiveType[item.room.liveType.rawValue] = item.identityKey
            if let index = indexByKey[item.oldKey] {
                let old = updatedList[index]
                identities.remove(old)
                let replacement = AppFavoriteModel.mergingRefreshIdentity(
                    old: old,
                    incoming: item.room,
                    identityKey: item.identityKey,
                    conflicts: identities.contains
                )
                identities.insert(replacement)
                updatedList[index] = replacement
                didModifyList = true
                appliedRooms.append(replacement)

                let newKey = AppFavoriteModel.favoriteUniqueKey(
                    for: replacement,
                    identityKey: item.identityKey
                )
                if newKey != item.oldKey {
                    keysChanged = true
                    refreshedRoomKeys?.remove(item.oldKey)
                    refreshedRoomKeys?.insert(newKey)
                }
                favoriteLastConfirmedAt.removeValue(forKey: item.oldKey)
                favoriteLastRefreshedAt.removeValue(forKey: item.oldKey)
                favoriteStatusFreshness.removeValue(forKey: item.oldKey)
                favoriteLastConfirmedAt[newKey] = updatedAt
                favoriteLastRefreshedAt[newKey] = updatedAt
                favoriteStatusFreshness[newKey] = .fresh(updatedAt: updatedAt)
            } else {
                favoriteLastConfirmedAt[item.oldKey] = updatedAt
                favoriteLastRefreshedAt[item.oldKey] = updatedAt
                favoriteStatusFreshness[item.oldKey] = .fresh(updatedAt: updatedAt)
                appliedRooms.append(item.room)
            }
        }

        if didModifyList {
            applyRoomList(updatedList, membershipChanged: keysChanged)
            schedulePatchPersistence()
        }
        return appliedRooms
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
    public func syncOnDemandFavorites() async {
        guard favoriteICloudSyncEnabled else { return }
        // 与直播共用成员对账任务。点播刷新无需探测任何直播状态。
        if cloudMembershipTask == nil { beginCloudMembershipSync(force: true) }
        await cloudMembershipTask?.value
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
    private func beginCloudMembershipSync(force: Bool = false) {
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

    @MainActor
    public func isPinned(_ room: LiveModel) -> Bool {
        // LiveModel 相等性只比较身份，单条收藏改变置顶时列表顺序也可能不变。
        _ = listVersion
        let key = favoriteKey(for: room)
        return roomList.first { $0.liveType == room.liveType && favoriteKey(for: $0) == key }?.pinnedAt != nil
    }

    @MainActor
    public func setFavoritePinned(_ pinned: Bool, for room: LiveModel) async {
        let key = favoriteKey(for: room)
        guard let index = roomList.firstIndex(where: { $0.liveType == room.liveType && favoriteKey(for: $0) == key }) else { return }
        let original = roomList[index]
        guard (original.pinnedAt != nil) != pinned else { return }
        let now = Date()
        let identity = favoriteIdentityKeysByLiveType[original.liveType.rawValue]
            ?? PlatformHostBehavior.favoriteIdentityKey(for: original.liveType)
        // 使操作前的成员回读失效。置顶不改变成员身份，不能取消正在提交的添加或旧键清理。
        localMembershipRevision &+= 1
        let memberRevision = localMembershipRevisionByKey[key]
        var updated = roomList
        updated[index].pinnedAt = pinned ? now : nil
        updated[index].identityUpdatedAt = now
        applyRoomList(updated, membershipChanged: false)

        let saved = await enqueueLocalEdit { stored in
            guard let index = stored.firstIndex(where: {
                $0.liveType == original.liveType && Self.favoriteUniqueKey(for: $0, identityKey: identity) == key
            }), (stored[index].identityUpdatedAt ?? .distantPast) <= now else { return false }
            stored[index].pinnedAt = pinned ? now : nil
            stored[index].identityUpdatedAt = now
            return true
        }
        guard localMembershipRevisionByKey[key] == memberRevision,
              let currentIndex = roomList.firstIndex(where: { favoriteKey(for: $0) == key && $0.identityUpdatedAt == now })
        else { return }
        guard saved else {
            var reverted = roomList
            reverted[currentIndex].pinnedAt = original.pinnedAt
            reverted[currentIndex].identityUpdatedAt = original.identityUpdatedAt
            applyRoomList(reverted, membershipChanged: false)
            return
        }
        guard favoriteICloudSyncEnabled else { return }
        let generation = syncEngine.generation
        await startCloudSyncIfNeeded()
        guard favoriteICloudSyncEnabled, syncEngine.generation == generation,
              localMembershipRevisionByKey[key] == memberRevision,
              favoriteRetryCoordinator?.isFavoriteRemovalPending(stableKey: key) != true,
              let current = roomList.first(where: { favoriteKey(for: $0) == key && $0.identityUpdatedAt == now })
        else { return }
        syncEngine.enqueueSave(current)
    }

    @MainActor
    public func addFavorite(room: LiveModel) async throws {
        guard !isFavorited(room: room), !roomList.contains(where: { Self.isSameStreamer($0, room) }) else { return }
        let consoleEntryId = PluginConsoleService.shared.log(tag: "Favorite", method: "addFavorite", status: .loading)
        PluginConsoleService.shared.updateRequest(id: consoleEntryId, body: AppFavoriteModel.consoleRequestBody(for: room))
        let consoleStart = Date()

        do {
            _ = try await insertFavorites([room])
        } catch {
            PluginConsoleService.shared.updateStatus(
                id: consoleEntryId, status: .error, duration: Date().timeIntervalSince(consoleStart),
                errorMessage: "无法写入本地收藏"
            )
            throw error
        }

        PluginConsoleService.shared.updateStatus(
            id: consoleEntryId,
            status: .success,
            duration: Date().timeIntervalSince(consoleStart),
            responseBody: AppFavoriteModel.consoleSuccessSummary(verb: "已收藏", room: room, totalCount: roomList.count)
        )
    }

    /// 等待持久化屏障时主线程仍可接收下一次增删。按用户操作顺序提交，本地完成即放行；
    /// 远端调度留在队列外，由每个成员自己的 revision 拦截过期操作。
    @MainActor
    private func serializeMembershipEdit<T: Sendable>(_ edit: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = membershipEdit
        let operation = Task { @MainActor in
            await previous?.value
            return try await edit()
        }
        membershipEdit = Task { _ = await operation.result }
        return try await operation.value
    }

    @MainActor
    func classifyFavorites(_ candidates: [LiveModel]) -> (added: [LiveModel], skipped: [LiveModel], keys: [String]) {
        let identities = Self.identityKeys(for: candidates, startingWith: membershipIdentities)
        var keys = favoriteKeys
        var index = FavoriteIdentityIndex(roomList)
        var added: [LiveModel] = []
        var addedKeys: [String] = []
        var skipped: [LiveModel] = []
        for room in candidates {
            let key = Self.favoriteUniqueKey(for: room, identityKey: identities[room.liveType.rawValue] ?? .roomId)
            guard !index.contains(room), keys.insert(key).inserted else {
                skipped.append(room)
                continue
            }
            var stamped = room
            if stamped.contentCategory == nil {
                stamped.contentCategory = installedContentCategoryResolver(room.liveType)
            }
            index.insert(stamped)
            added.append(stamped)
            addedKeys.append(key)
        }
        return (added, skipped, addedKeys)
    }

    @MainActor
    func insertFavorites(_ candidates: [LiveModel]) async throws -> (added: [LiveModel], skipped: [LiveModel]) {
        let (added, skipped, revisions) = try await serializeMembershipEdit { [self] in
            let (added, skipped, keys) = classifyFavorites(candidates)
            guard !added.isEmpty else { return (added, skipped, [String: UInt64]()) }

            // 先持久撤销旧删除意图，再发布本次新增。关闭同步时也不能让待重试的旧删除复活。
            try await favoriteRetryCoordinator?.recordFavoriteAdditions(added, pendingOnly: !favoriteICloudSyncEnabled)

            localMembershipRevision &+= 1
            var revisions: [String: UInt64] = [:]
            for key in keys {
                revisions[key] = nextLocalMembershipRevision(for: key)
            }
            // 与逐条插入首个非直播位置的顺序一致。仅修改最新本地快照，保留并发云端成员变化。
            let ordered = added.filter { $0.liveState == LiveState.live.rawValue }
                + added.reversed().filter { $0.liveState != LiveState.live.rawValue }
            let saved = await enqueueLocalEdit { stored in
                let existing = FavoriteIdentityIndex(stored)
                let additions = ordered.filter { !existing.contains($0) }
                let position = stored.firstIndex { $0.liveState != LiveState.live.rawValue } ?? stored.endIndex
                stored.insert(contentsOf: additions, at: position)
                return true
            }
            guard saved else { throw CocoaError(.fileWriteUnknown) }
            var updated = roomList
            let existing = FavoriteIdentityIndex(updated)
            let position = updated.firstIndex { $0.liveState != LiveState.live.rawValue } ?? updated.endIndex
            updated.insert(contentsOf: ordered.filter { !existing.contains($0) }, at: position)
            applyRoomList(updated)
            return (added, skipped, revisions)
        }

        if !added.isEmpty, favoriteICloudSyncEnabled {
            let generation = syncEngine.generation
            await startCloudSyncIfNeeded()
            if favoriteICloudSyncEnabled, syncEngine.generation == generation {
                let current = added.filter {
                    let key = favoriteKey(for: $0)
                    return favoriteKeys.contains(key) && localMembershipRevisionByKey[key] == revisions[key]
                }
                syncEngine.enqueueAdditions(current)
                lastSyncError = nil
            }
        }
        return (added, skipped)
    }

    @MainActor
    public func removeFavoriteRoom(room: LiveModel) async throws {
        let consoleEntryId = PluginConsoleService.shared.log(tag: "Favorite", method: "removeFavoriteRoom", status: .loading)
        PluginConsoleService.shared.updateRequest(id: consoleEntryId, body: AppFavoriteModel.consoleRequestBody(for: room))
        let consoleStart = Date()

        let (targetKey, membershipIntent, removalRevision) = try await serializeMembershipEdit { [self] in
            // 删除意图落盘成功后才移除本地成员。
            let removalRevision = favoriteICloudSyncEnabled
                ? try await favoriteRetryCoordinator?.recordFavoriteRemoval(room)
                : nil
            localMembershipRevision &+= 1
            let targetKey = favoriteKey(for: room)
            let membershipIntent = nextLocalMembershipRevision(for: targetKey)
            roomList.removeAll(where: { favoriteKey(for: $0) == targetKey })
            for index in groupedRoomList.indices {
                groupedRoomList[index].roomList.removeAll(where: { favoriteKey(for: $0) == targetKey })
            }
            groupedRoomList.removeAll(where: { $0.roomList.isEmpty })
            listVersion &+= 1
            let identity = favoriteIdentityKeysByLiveType[room.liveType.rawValue]
                ?? PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
            await enqueueLocalEdit { rooms in
                rooms.removeAll { $0.liveType == room.liveType && Self.favoriteUniqueKey(for: $0, identityKey: identity) == targetKey }
                return true
            }
            return (targetKey, membershipIntent, removalRevision)
        }

        // 云端删除(非阻塞):交给 CKSyncEngine 入队。
        if favoriteICloudSyncEnabled {
            await startCloudSyncIfNeeded()
            let key = AppFavoriteModel.favoriteUniqueKey(for: room)
            if localMembershipRevisionByKey[targetKey] == membershipIntent,
               !roomList.contains(where: { favoriteKey(for: $0) == targetKey }),
               let removalRevision,
               favoriteRetryCoordinator?.favoriteRemovalIsCurrent(
                   stableKey: key,
                   revision: removalRevision
               ) == true {
                syncEngine.enqueueDelete(room, revision: removalRevision)
            }
            lastSyncError = nil
        }

        PluginConsoleService.shared.updateStatus(
            id: consoleEntryId,
            status: .success,
            duration: Date().timeIntervalSince(consoleStart),
            responseBody: AppFavoriteModel.consoleSuccessSummary(verb: "已取消收藏", room: room, totalCount: roomList.count)
        )
    }

    @MainActor
    private func nextLocalMembershipRevision(for key: String) -> UInt64 {
        let revision = (localMembershipRevisionByKey[key] ?? 0) &+ 1
        localMembershipRevisionByKey[key] = revision
        return revision
    }

    private static func hasSameFavoriteIdentity(_ lhs: LiveModel, _ rhs: LiveModel) -> Bool {
        lhs.liveType == rhs.liveType &&
        lhs.roomId == rhs.roomId &&
        lhs.userId == rhs.userId &&
        lhs.userName == rhs.userName &&
        lhs.roomTitle == rhs.roomTitle &&
        lhs.userHeadImg == rhs.userHeadImg &&
        (lhs.identityUpdatedAt ?? .distantPast) >= (rhs.identityUpdatedAt ?? .distantPast)
    }

    @MainActor
    public func refreshView() {
        // 使用抽取的分组方法，消除重复代码（仅包含直播收藏，点播/短剧由 onDemandRoomList 承载）。
        let style = AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) ?? .liveState
        self.groupedRoomList = liveRoomList.groupedBySections(style: style)
        listVersion &+= 1
    }
}
