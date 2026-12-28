//
//  FavoriteSyncEngine.swift
//  AngelLiveCore
//
//  收藏的 CKSyncEngine 同步引擎。
//
//  分工:
//  - 本地真相 = FavoriteLocalStore(Phase②)。
//  - 本引擎负责收藏成员、身份及置顶状态在本地与 iCloud 自定义 Zone 之间的增量对齐;
//    自带退避/续传/读 retryAfter/增量。
//  - 直播状态刷新(逐房间 API)不走本引擎,仍由上层在本地列表上做。
//
//  灰度策略:迁移即切换(用户已确认)。首次启动把旧默认 Zone 的 favorite_streamers
//  记录一次性导入自定义 Zone;不删除默认 Zone 记录(旧版本设备仍在用)。
//
//  注:CKSyncEngine 需要 iOS/macOS/tvOS 17+,本包部署目标满足。
//

import Foundation
import CloudKit
import os

/// Each engine owns one session. The local store checks the session before committing
/// a versioned write. Stopping a session never waits for encoding or disk access.
final class FavoriteSyncSession: Sendable {
    private struct State {
        var active = true
        var pending: [String: UUID] = [:]
        var sending: [String: UUID] = [:]
        var sendTask: Task<Void, Never>?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    @MainActor var repairCanonical: [String: String] = [:]
    @MainActor var repairFinished = false
    /// 仅保留待重试的服务器版本。重试必须在服务器副本上写入，沿用其 changeTag。
    @MainActor var retryRecords: [CKRecord.ID: CKRecord] = [:]
    /// 当前批次送出的本地版本。较早保存的回执不能清除同一主键随后发生的更新。
    @MainActor var sendingVersions: [CKRecord.ID: Date] = [:]

    var isActive: Bool { state.withLock { $0.active } }

    func invalidate() {
        state.withLock {
            $0.active = false
            $0.sendTask?.cancel()
            $0.sendTask = nil
        }
    }

    func save(_ rooms: [LiveModel], revision: UInt64, to store: isolated FavoriteLocalStore) -> Bool {
        store.save(rooms, ifRevisionMatches: revision, session: self)
    }

    /// 调用方在各自文件的唯一存储 actor 上串行读写。原子替换保留旧映射有效性。
    /// stop 可以在磁盘忙时立即返回；若它先于提交完成，下一次读取前必须撤回旧会话的写入。
    @discardableResult
    func commit(to url: URL, replacingFile: () throws -> Void) throws -> Bool {
        guard isActive else { return false }
        let previous: Data?
        do {
            previous = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch CocoaError.fileReadNoSuchFile {
            previous = nil
        }
        guard isActive else { return false }
        try replacingFile()
        if isActive { return true }
        if let previous {
            try previous.write(to: url, options: .atomic)
        } else {
            try FileManager.default.removeItem(at: url)
        }
        return false
    }

    func queueDelete(key: String, revision: UUID) {
        state.withLock { $0.pending[key] = revision }
    }

    func cancelDelete(key: String) {
        state.withLock { $0.pending[key] = nil }
    }

    func beginSendingDeletes(keys: [String]) {
        state.withLock { state in
            for key in keys { state.sending[key] = state.pending[key] }
        }
    }

    func acknowledgeDelete(key: String) -> UUID? {
        state.withLock { state in
            guard state.active, let sent = state.sending.removeValue(forKey: key),
                  state.pending[key] == sent else { return nil }
            return state.pending.removeValue(forKey: key)
        }
    }

    func requestSend(_ engine: CKSyncEngine) {
        state.withLock { state in
            guard state.active, state.sendTask == nil else { return }
            state.sendTask = Task {
                defer { self.state.withLock { $0.sendTask = nil } }
                guard !Task.isCancelled else { return }
                do { try await engine.sendChanges() } catch {
                    Logger.warning("收藏上传未完成", category: .general)
                }
            }
        }
    }
}

/// 读写使用同一 actor。等候入队时若会话已被替换，不再推进旧检查点。
private actor FavoriteSyncCheckpoint {
    private var stateURL: URL {
        #if os(tvOS)
        // tvOS 的本地文件只作缓存；丢失后以 nil state 重新获取云端变更。
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        let dir = base.appendingPathComponent("AngelLive", isDirectory: true)
        return dir.appendingPathComponent("favorites-sync-state.dat")
    }

    func loadState() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? PropertyListDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    func saveState(_ state: CKSyncEngine.State.Serialization, session: FavoriteSyncSession) {
        guard session.isActive else { return }
        do {
            let data = try PropertyListEncoder().encode(state)
            let url = stateURL
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try session.commit(to: url) { try data.write(to: url, options: .atomic) }
        } catch {
            Logger.warning("保存 CKSyncEngine state 失败: \(error.localizedDescription)", category: .general)
        }
    }
}

public final class FavoriteSyncEngine: Sendable {
    public static let shared = FavoriteSyncEngine()

    // MARK: - 配置

    private let containerID = "iCloud.icloud.dev.igod.simplelive"
    private let zoneName = "FavoritesZone"
    private static let recordType = "favorite_streamers"
    private let zoneID: CKRecordZone.ID
    private let localStore: FavoriteLocalStore
    private let checkpoint = FavoriteSyncCheckpoint()

    private struct Run: Sendable {
        let engine: CKSyncEngine
        let session: FavoriteSyncSession
        let account: String
        let firstAccountBinding: Bool
        let needsRepair: Bool
    }
    private struct Lifecycle {
        var generation: UInt64 = 0
        var session: FavoriteSyncSession
        var run: Run?
        var accountMismatch = false
    }
    // The lock protects the published run and its account, never checkpoint I/O.
    // A delegate must match its originating engine before using the run.
    private let lifecycle: OSAllocatedUnfairLock<Lifecycle>
    private var run: Run? { lifecycle.withLock { $0.run } }
    var generation: UInt64 { lifecycle.withLock { $0.generation } }
    var hasConflictingAccount: Bool { lifecycle.withLock { $0.accountMismatch } }
    private static let ownerKey = "FavoriteSyncEngine.localOwner.v1"

    /// 引擎从云端拉到变更后,回调上层在主线程刷新 roomList。
    /// 回调标 `@MainActor`:唯一的订阅方 `AppFavoriteModel` 是 nonisolated 类 + 逐方法
    /// `@MainActor`(见该类注释:类级隔离会破坏 tvOS 的构造时机)。把闭包本身钉在主 actor 上,
    /// 捕获的 `self` 就始终不离开主 actor,无需把非 Sendable 的它跨隔离域传递。
    @MainActor public var onRemoteChange: (@MainActor @Sendable () async -> Void)?

    private static let migrationDoneKey = "FavoriteSyncEngine.defaultZoneMigrationDone.v1"

    /// 一次性「re-key 全量对账」标记。修复历史上 userId 主键导致的 key 分裂:
    /// 重置 token 全量拉一次,把所有 recordName 迁到稳定 key,
    /// 并删掉同一主播的多余记录。每个用户升级后自动跑一次,用户无感、无需重装。
    /// (稳定 key 见 AppFavoriteModel.favoriteUniqueKey,roomId 优先)
    private static let reKeyRepairKey = "FavoriteSyncEngine.reKeyRepair.v1"

    init(localStore: FavoriteLocalStore = .shared, session: FavoriteSyncSession = FavoriteSyncSession()) {
        self.localStore = localStore
        lifecycle = OSAllocatedUnfairLock(initialState: Lifecycle(session: session))
        zoneID = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }

    // MARK: - 启动

    /// Called off the main actor. A settings change during account lookup invalidates this start.
    @concurrent func start(generation expected: UInt64) async {
        guard generation == expected, run == nil else { return }
        let account: String
        do {
            account = try await LivePersistentSyncRetryExecutor().currentAccountScope()
        } catch {
            // Keep offline edits queued for a previously verified owner. A batch still
            // needs a fresh account check before it can reach CloudKit.
            guard !hasConflictingAccount, SyncError.from(error).isRetryable,
                  let owner = UserDefaults.standard.string(forKey: Self.ownerKey) else { return }
            account = owner
        }
        guard let container = try? LivePersistentSyncRetryExecutor.cloudContainer(identifier: containerID) else { return }
        let database = container.privateCloudDatabase
        await PersistentSyncRetryCoordinator.shared.prepare()
        let repair = !UserDefaults.standard.bool(forKey: Self.reKeyRepairKey)
        let serialization = repair ? nil : await checkpoint.loadState()
        let started = lifecycle.withLock { state -> Run? in
            guard state.generation == expected, state.run == nil else { return nil }
            let owner = UserDefaults.standard.string(forKey: Self.ownerKey)
            if let owner, owner != account {
                state.accountMismatch = true
                return nil
            }
            state.accountMismatch = false
            UserDefaults.standard.set(account, forKey: Self.ownerKey)
            let config = CKSyncEngine.Configuration(
                database: database, stateSerialization: serialization, delegate: self
            )
            let run = Run(engine: CKSyncEngine(config), session: state.session, account: account,
                          firstAccountBinding: owner == nil, needsRepair: repair)
            state.run = run
            return run
        }
        guard let started else { return }
        started.engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        await MainActor.run {
            guard started.session.isActive else { return }
            resumePendingDeletes(PersistentSyncRetryCoordinator.shared.pendingFavoriteZoneDeleteIntents())
        }
    }

    public func stop() { stop(accountChangeFrom: nil, previousAccount: nil) }

    private func hasVerifiedOwner(_ run: Run) async -> Bool {
        guard run.session.isActive else { return false }
        do {
            let current = try await LivePersistentSyncRetryExecutor().currentAccountScope()
            if current == run.account { return run.session.isActive }
        } catch let error as CKError where error.code == .notAuthenticated {
            // An explicit sign-out invalidates pending work just like a switch.
        } catch {
            return false
        }
        stop(accountChangeFrom: run.engine, previousAccount: run.account)
        return false
    }

    private func stop(accountChangeFrom expected: CKSyncEngine?, previousAccount: String?) {
        let stopped = lifecycle.withLock { state -> CKSyncEngine? in
            if let expected, state.run?.engine !== expected { return nil }
            let stopped = state.run
            state.session.invalidate()
            state.generation &+= 1
            state.session = FavoriteSyncSession()
            state.run = nil
            if let previousAccount {
                UserDefaults.standard.set(previousAccount, forKey: Self.ownerKey)
                state.accountMismatch = true
                // Only the original owner may reopen this checkpoint and its pending writes.
            }
            return stopped?.engine
        }
        if let stopped { Task { await stopped.cancelOperations() } }
    }

    // MARK: - 本地变更入队(由 AppFavoriteModel 在加/删收藏后调用)

    @MainActor public func enqueueSave(_ room: LiveModel) {
        enqueueAdditions([room])
    }

    @MainActor func enqueueAdditions(_ rooms: [LiveModel]) {
        guard let run, !rooms.isEmpty else { return }
        let ids = AppFavoriteModel.stableKeys(for: rooms).map { key in
            run.session.cancelDelete(key: key)
            return recordID(forKey: key)
        }
        run.engine.state.remove(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
        run.engine.state.add(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
        run.session.requestSend(run.engine)
    }

    @MainActor public func enqueueDelete(_ room: LiveModel, revision: UUID) {
        let key = AppFavoriteModel.favoriteUniqueKey(for: room)
        enqueueDelete(stableKey: key, revision: revision)
    }

    @MainActor func resumePendingDeletes(_ intents: [(stableKey: String, revision: UUID)]) {
        for intent in intents {
            guard PersistentSyncRetryCoordinator.shared.favoriteRemovalIsCurrent(
                stableKey: intent.stableKey, revision: intent.revision
            ) else { continue }
            enqueueDelete(stableKey: intent.stableKey, revision: intent.revision)
        }
    }

    @MainActor private func enqueueDelete(stableKey key: String, revision: UUID) {
        guard let run else { return }
        let engine = run.engine
        run.session.retryRecords[recordID(forKey: key)] = nil
        run.session.queueDelete(key: key, revision: revision)
        engine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID(forKey: key))])
        engine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID(forKey: key))])
        Logger.info("⏱️ enqueueDelete key=\(key) → 催 sendChanges", category: .general)
        run.session.requestSend(engine)
    }

    /// 刷新后发现身份元数据(roomId/userId/昵称/头像/标题)变化时的**窄回写入口**。
    /// 与 `enqueueSave` 不同:它显式处理 re-key(主键随身份从旧 key 迁到新 key)——
    /// 主键变了就「删旧 + 存新」,没变就只存新。云端记录不携带 `liveState`。
    /// 调用前提:调用方已先把 `room`(含新 identityUpdatedAt)落入本地真相,
    /// 这样 `nextRecordZoneChangeBatch` 的 recordProvider 能按新 key 找到它(见 §步骤4)。
    /// 身份比较只用稳定 key,不用 `LiveModel.==`(== 仅看 liveType+roomId,会误判)。
    @MainActor public func enqueueIdentityMetadataRefresh(oldKey: String, room: LiveModel) {
        guard let run else { return }
        let engine = run.engine
        let newKey = AppFavoriteModel.favoriteUniqueKey(for: room)
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        if oldKey != newKey {
            run.session.retryRecords[recordID(forKey: oldKey)] = nil
            changes.append(.deleteRecord(recordID(forKey: oldKey)))
        }
        changes.append(.saveRecord(recordID(forKey: newKey)))
        engine.state.add(pendingRecordZoneChanges: changes)
        Logger.info("⏱️ enqueueIdentityMetadataRefresh oldKey=\(oldKey) newKey=\(newKey) → 催 sendChanges", category: .general)
        run.session.requestSend(engine)
    }

    /// 批量入队保存(用于全量对账把本地独有记录补推上云)。交给引擎自动同步发送。
    private func enqueueSaves(_ rooms: [LiveModel], run: Run) {
        guard run.session.isActive, !rooms.isEmpty else { return }
        let changes = rooms.map {
            CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID(forKey: AppFavoriteModel.favoriteUniqueKey(for: $0)))
        }
        run.engine.state.add(pendingRecordZoneChanges: changes)
    }

    /// 手动触发一次拉取(如回前台 / 网络恢复)。
    public func fetchChanges() async {
        guard let engine = run?.engine else { return }
        do { try await engine.fetchChanges() } catch {
            Logger.warning("fetchChanges 失败: \(error.localizedDescription)", category: .general)
        }
    }

    // MARK: - 全量成员对账(不依赖 CKSyncEngine token)

    static let cloudDateTolerance: TimeInterval = 0.001

    /// CloudKit `CKRecord` dates can lose sub-millisecond precision in transit.
    static func cloudDatesEqual(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case (let a?, let b?): abs(a.timeIntervalSince(b)) < cloudDateTolerance
        default: false
        }
    }

    static func isCloudDate(_ lhs: Date?, strictlyNewerThan rhs: Date?) -> Bool {
        guard let lhs else { return false }
        guard let rhs else { return true }
        return lhs.timeIntervalSince(rhs) >= cloudDateTolerance
    }

    /// 比较云端同步关心的成员与身份字段，忽略本地瞬时直播状态和 CloudKit 亚毫秒时间精度误差。
    static func roomsHaveCloudDifference(_ lhs: [LiveModel], _ rhs: [LiveModel]) -> Bool {
        guard lhs.count == rhs.count else { return true }
        return zip(lhs, rhs).contains { a, b in
            a.liveType != b.liveType
                || a.roomId != b.roomId
                || a.userId != b.userId
                || a.userName != b.userName
                || a.roomTitle != b.roomTitle
                || a.roomCover != b.roomCover
                || a.userHeadImg != b.userHeadImg
                || a.contentCategory != b.contentCategory
                || !cloudDatesEqual(a.identityUpdatedAt, b.identityUpdatedAt)
                || !cloudDatesEqual(a.pinnedAt, b.pinnedAt)
        }
    }

    struct FullReconcilePlan: Sendable {
        let merged: [LiveModel]
        let changed: Bool
        let uploads: [LiveModel]
    }

    static func fullReconcilePlan(
        local: [LiveModel],
        server: [LiveModel],
        isRemovalPending: (String) -> Bool
    ) -> FullReconcilePlan {
        let merged = mergingCloudRooms(server, into: local)
        let changed = roomsHaveCloudDifference(merged, local)
        let serverByKey = Dictionary(server.map { (AppFavoriteModel.favoriteUniqueKey(for: $0), $0) },
                                     uniquingKeysWith: { first, _ in first })
        let uploads = merged.filter { item in
            let key = AppFavoriteModel.favoriteUniqueKey(for: item)
            guard !isRemovalPending(key) else { return false }
            guard let remote = serverByKey[key] ?? server.first(where: { AppFavoriteModel.isSameStreamer($0, item) })
            else { return true }
            return !cloudDatesEqual(item.pinnedAt, remote.pinnedAt)
                && isCloudDate(item.identityUpdatedAt, strictlyNewerThan: remote.identityUpdatedAt)
        }
        return FullReconcilePlan(merged: merged, changed: changed, uploads: uploads)
    }

    /// 直接查询自定义 zone 的所有 favorite_streamers,把本地缺的补上(只增不删)。
    /// 用途:CKSyncEngine 的增量 token 会漂(卡死后对端新增永远拉不到),
    /// 故下拉刷新/启动时做一次 authoritative 全量对账兜底。收藏量小(百级),成本极低。
    /// 只增不删:避免误删「本地刚加、尚未推上去」的记录;跨端删除仍走引擎正常路径。
    @MainActor public func fullReconcile() async {
        guard let run else { return }
        let coordinator = PersistentSyncRetryCoordinator.shared
        let revision = coordinator.favoriteMembershipRevision()
        let zone = CKRecordZone.ID(zoneName: zoneName, ownerName: run.account)
        let fetched = await fetchAllZoneRecords(database: run.engine.database, zoneID: zone)
        guard !fetched.isEmpty, await hasVerifiedOwner(run), coordinator.favoriteMembershipIsCurrent(revision) else { return }
        let server = fetched.filter {
            !coordinator.isFavoriteRemovalPending(stableKey: AppFavoriteModel.favoriteUniqueKey(for: $0))
        }
        guard !server.isEmpty else { return }
        let snapshot = await localStore.loadVersioned()
        guard run.session.isActive, coordinator.favoriteMembershipIsCurrent(revision) else { return }

        let plan = Self.fullReconcilePlan(
            local: snapshot.rooms,
            server: server,
            isRemovalPending: { coordinator.isFavoriteRemovalPending(stableKey: $0) }
        )
        guard plan.changed || !plan.uploads.isEmpty else { return }
        if plan.changed {
            guard await run.session.save(plan.merged, revision: snapshot.revision, to: localStore),
                  run.session.isActive, coordinator.favoriteMembershipIsCurrent(revision) else { return }
        }
        enqueueSaves(plan.uploads, run: run)
        if plan.changed { await onRemoteChange?() }
    }

    /// 分页拉取 zone 内全部记录,按稳定 key 去重后返回。查询失败返回空。
    private func fetchAllZoneRecords(database db: CKDatabase, zoneID: CKRecordZone.ID) async -> [LiveModel] {
        var models: [LiveModel] = []
        var cursor: CKQueryOperation.Cursor?
        repeat {
            do {
                let page: (matchResults: [(CKRecord.ID, Result<CKRecord, Error>)], queryCursor: CKQueryOperation.Cursor?)
                if let c = cursor {
                    page = try await db.records(continuingMatchFrom: c)
                } else {
                    let query = CKQuery(recordType: Self.recordType, predicate: NSPredicate(value: true))
                    page = try await db.records(matching: query, inZoneWith: zoneID,
                                                desiredKeys: nil,
                                                resultsLimit: CKQueryOperation.maximumResults)
                }
                for (_, result) in page.matchResults {
                    do {
                        if let model = FavoriteService.liveModel(from: try result.get()) { models.append(model) }
                    } catch let error as CKError where error.code == .unknownItem { continue }
                }
                cursor = page.queryCursor
            } catch {
                Logger.warning("fullReconcile 查询失败: \(error.localizedDescription)", category: .general)
                return []
            }
        } while cursor != nil
        // 多维度去重:服务器若因 roomId 每场变而存了同主播多条,在此合并。
        return AppFavoriteModel.deduplicated(models)
    }

    // MARK: - 记录映射

    private func recordID(forKey key: String) -> CKRecord.ID {
        CKRecord.ID(recordName: key, zoneID: zoneID)
    }

    // MARK: - 应用云端变更到本地真相

    /// 同键采用较新的云端身份，直播状态仍以本地为准。换键时同一主播的置顶操作仍有效。
    static func mergingCloudRooms(
        _ modifications: [LiveModel], into local: [LiveModel], removing deletionKeys: Set<String> = []
    ) -> [LiveModel] {
        var rooms = local
        var byKey = Dictionary(rooms.indices.map { (AppFavoriteModel.favoriteUniqueKey(for: rooms[$0]), $0) },
                               uniquingKeysWith: { _, last in last })
        let removed = deletionKeys.compactMap { byKey[$0].map { rooms[$0] } }
        for remote in modifications {
            let key = AppFavoriteModel.favoriteUniqueKey(for: remote)
            if let index = byKey[key] {
                if isCloudDate(remote.identityUpdatedAt, strictlyNewerThan: rooms[index].identityUpdatedAt) {
                    rooms[index] = AppFavoriteModel.mergingFavoriteMetadata(from: remote, into: rooms[index])
                }
            } else {
                byKey[key] = rooms.count
                if let previous = removed.first(where: { AppFavoriteModel.isSameStreamer($0, remote) }) {
                    rooms.append(AppFavoriteModel.mergingFavoriteMetadata(
                        from: remote, into: previous, keepingIdentityOf: remote
                    ))
                } else {
                    rooms.append(remote)
                }
            }
        }
        rooms.removeAll { deletionKeys.contains(AppFavoriteModel.favoriteUniqueKey(for: $0)) }
        return AppFavoriteModel.deduplicated(rooms)
    }

    enum ApplyFetchedResult: Equatable, Sendable {
        case applied(changed: Bool)
        case failed
    }

    /// Retry the entire batch against the new snapshot; a deletion is meaningful even
    /// if an unrelated favorite was added between the read and the versioned write.
    @MainActor static func applyFetched(
        modifications: [LiveModel], deletionKeys: Set<String>, session: FavoriteSyncSession,
        localStore: FavoriteLocalStore, coordinator: PersistentSyncRetryCoordinator,
        pendingSaves: () -> Set<String>, save: ([LiveModel], UInt64) async -> Bool
    ) async -> Bool {
        let result = await applyFetchedDetailed(
            modifications: modifications, deletionKeys: deletionKeys, session: session,
            localStore: localStore, coordinator: coordinator, pendingSaves: pendingSaves, save: save
        )
        if case .applied = result { return true }
        return false
    }

    @MainActor static func applyFetchedDetailed(
        modifications: [LiveModel], deletionKeys: Set<String>, session: FavoriteSyncSession,
        localStore: FavoriteLocalStore, coordinator: PersistentSyncRetryCoordinator,
        pendingSaves: () -> Set<String>, save: ([LiveModel], UInt64) async -> Bool
    ) async -> ApplyFetchedResult {
        for _ in 0..<3 {
            guard session.isActive else { return .failed }
            let membership = coordinator.favoriteMembershipRevision()
            let snapshot = await localStore.loadVersioned()
            guard session.isActive else { return .failed }
            guard coordinator.favoriteMembershipIsCurrent(membership) else { continue }
            let changes = modifications.filter {
                !coordinator.isFavoriteRemovalPending(stableKey: AppFavoriteModel.favoriteUniqueKey(for: $0))
            }
            let removed = deletionKeys.subtracting(pendingSaves())
            let rooms = mergingCloudRooms(changes, into: snapshot.rooms, removing: removed)
            guard coordinator.favoriteMembershipIsCurrent(membership) else { continue }
            guard roomsHaveCloudDifference(rooms, snapshot.rooms) else {
                return session.isActive ? .applied(changed: false) : .failed
            }
            if await save(rooms, snapshot.revision) {
                return session.isActive ? .applied(changed: true) : .failed
            }
        }
        return .failed
    }

    // MARK: - 一次性 re-key 全量对账(把旧 recordName 迁到稳定 key + 删重复)

    /// 在全量拉取的每个批次上:对每条服务器记录算出稳定 key,
    /// - 若 recordName ≠ 稳定 key:删旧记录 + 以稳定 key 存新记录(re-key);
    /// - 若同一稳定 key 已保留过一条:这条是同主播的重复,删掉(保留先到的)。
    /// 本地侧由 applyFetched 按稳定 key 自动去重,故本方法只负责让**服务器**收敛。
    @MainActor private func reKeyDuringRepair(records: [CKRecord], run: Run) {
        guard run.session.isActive, run.needsRepair, !run.session.repairFinished else { return }
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        for record in records {
            guard let model = FavoriteService.liveModel(from: record) else { continue }
            let key = AppFavoriteModel.favoriteUniqueKey(for: model)
            guard !PersistentSyncRetryCoordinator.shared.isFavoriteRemovalPending(stableKey: key) else { continue }
            let old = record.recordID.recordName
            if old != key {
                changes.append(.deleteRecord(record.recordID))
                if run.session.repairCanonical[key] == nil {
                    changes.append(.saveRecord(recordID(forKey: key)))
                }
            }
            run.session.repairCanonical[key] = old
        }
        if !changes.isEmpty, run.session.isActive {
            run.engine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    // MARK: - 默认 Zone → 自定义 Zone 一次性迁移

    /// 把旧默认 Zone 的 favorite_streamers 导入自定义 Zone(幂等,基于 uniqueKey 作为 recordName)。
    @MainActor public func migrateFromDefaultZoneIfNeeded() async {
        guard !UserDefaults.standard.bool(forKey: Self.migrationDoneKey), let run else { return }
        let coordinator = PersistentSyncRetryCoordinator.shared
        let revision = coordinator.favoriteMembershipRevision()
        do {
            let zone = CKRecordZone.ID(zoneName: CKRecordZone.ID.defaultZoneName, ownerName: run.account)
            let legacy = try await FavoriteService.searchRecord(in: zone)
            guard await hasVerifiedOwner(run), coordinator.favoriteMembershipIsCurrent(revision) else { return }
            if !legacy.isEmpty {
                let snapshot = await localStore.loadVersioned()
                guard run.session.isActive, coordinator.favoriteMembershipIsCurrent(revision) else { return }
                let additions = legacy.filter {
                    !coordinator.isFavoriteRemovalPending(stableKey: AppFavoriteModel.favoriteUniqueKey(for: $0))
                }
                let rooms = Self.mergingCloudRooms(additions, into: snapshot.rooms)
                guard await run.session.save(rooms, revision: snapshot.revision, to: localStore),
                      run.session.isActive, coordinator.favoriteMembershipIsCurrent(revision) else { return }
                let migratedKeys = Set(additions.map(AppFavoriteModel.favoriteUniqueKey(for:)))
                let migrated = rooms.filter { room in
                    let key = AppFavoriteModel.favoriteUniqueKey(for: room)
                    guard !coordinator.isFavoriteRemovalPending(stableKey: key) else { return false }
                    return migratedKeys.contains(key) || additions.contains { AppFavoriteModel.isSameStreamer(room, $0) }
                }
                enqueueSaves(migrated, run: run)
            }
            lifecycle.withLock { state in
                if state.run?.engine === run.engine { UserDefaults.standard.set(true, forKey: Self.migrationDoneKey) }
            }
            if !legacy.isEmpty, run.session.isActive { await onRemoteChange?() }
        } catch {
            Logger.warning("默认 Zone 收藏读取未完成，将重试迁移", category: .general)
        }
    }

    /// 服务器冲突必须用带 changeTag 的服务器记录重试。只处理仍然存在的成员，
    /// 迟到的回执不能把已删除的收藏加回来，也不能吞掉上传期间的下一次置顶操作。
    @MainActor
    private func reconcileSaves(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, run: Run) async {
        let versions = run.session.sendingVersions
        run.session.sendingVersions.removeAll(keepingCapacity: true)
        let conflicts = sent.failedRecordSaves.compactMap { failure -> CKRecord? in
            guard failure.error.code == .serverRecordChanged,
                  let server = failure.error.serverRecord, server.recordID == failure.record.recordID else { return nil }
            return server
        }
        let records = sent.savedRecords + conflicts
        guard !records.isEmpty else { return }
        for record in records { run.session.retryRecords[record.recordID] = nil }
        if !conflicts.isEmpty {
            guard await hasVerifiedOwner(run) else { return }
        }
        let conflictIDs = Set(conflicts.map(\.recordID))
        let coordinator = PersistentSyncRetryCoordinator.shared
        for _ in 0..<3 {
            let membership = coordinator.favoriteMembershipRevision()
            let snapshot = await localStore.loadVersioned()
            guard run.session.isActive else { return }
            guard coordinator.favoriteMembershipIsCurrent(membership) else { continue }
            let byKey = Dictionary(snapshot.rooms.map { (AppFavoriteModel.favoriteUniqueKey(for: $0), $0) },
                                   uniquingKeysWith: { _, last in last })
            var updates: [LiveModel] = []
            var retries: [CKRecord] = []
            for record in records {
                let id = record.recordID
                guard let local = byKey[id.recordName],
                      !coordinator.isFavoriteRemovalPending(stableKey: id.recordName) else { continue }
                if conflictIDs.contains(id) {
                    guard let remote = FavoriteService.liveModel(from: record),
                          AppFavoriteModel.favoriteUniqueKey(for: remote) == id.recordName else { continue }
                    if Self.isCloudDate(remote.identityUpdatedAt, strictlyNewerThan: local.identityUpdatedAt) {
                        updates.append(remote)
                    } else if Self.isCloudDate(local.identityUpdatedAt, strictlyNewerThan: remote.identityUpdatedAt) {
                        retries.append(record)
                    }
                } else if let sentDate = versions[id],
                          Self.isCloudDate(local.identityUpdatedAt, strictlyNewerThan: sentDate) {
                    retries.append(record)
                }
            }
            if !updates.isEmpty {
                let rooms = Self.mergingCloudRooms(updates, into: snapshot.rooms)
                guard await run.session.save(rooms, revision: snapshot.revision, to: localStore) else { continue }
            }
            guard run.session.isActive, coordinator.favoriteMembershipIsCurrent(membership) else { continue }
            for record in retries { run.session.retryRecords[record.recordID] = record }
            if !retries.isEmpty {
                run.engine.state.add(pendingRecordZoneChanges: retries.map { .saveRecord($0.recordID) })
            }
            if !updates.isEmpty { await onRemoteChange?() }
            return
        }
    }
}

// MARK: - CKSyncEngineDelegate

extension FavoriteSyncEngine: CKSyncEngineDelegate {

    @MainActor public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard let run, run.engine === syncEngine else { return }
        switch event {
        case .stateUpdate(let update):
            let snapshot = lifecycle.withLock { state in
                state.run?.engine === syncEngine ? update.stateSerialization : nil
            }
            if let snapshot { await checkpoint.saveState(snapshot, session: run.session) }

        case .accountChange(let change):
            switch change.changeType {
            case .signOut(let previous):
                stop(accountChangeFrom: syncEngine, previousAccount: run.firstAccountBinding ? previous.recordName : run.account)
            case .switchAccounts(let previous, let current):
                if run.firstAccountBinding || current.recordName != run.account {
                    stop(accountChangeFrom: syncEngine, previousAccount: run.firstAccountBinding ? previous.recordName : run.account)
                }
            case .signIn(let current) where current.recordName != run.account:
                stop(accountChangeFrom: syncEngine, previousAccount: run.account)
            default: break
            }

        case .fetchedRecordZoneChanges(let changes):
            guard await hasVerifiedOwner(run) else {
                if run.session.isActive { stop(accountChangeFrom: syncEngine, previousAccount: nil) }
                return
            }
            let records = changes.modifications.map(\.record)
            let result = await Self.applyFetchedDetailed(
                modifications: records.compactMap(FavoriteService.liveModel(from:)),
                deletionKeys: Set(changes.deletions.map { $0.recordID.recordName }),
                session: run.session, localStore: localStore, coordinator: .shared,
                pendingSaves: {
                    Set(syncEngine.state.pendingRecordZoneChanges.compactMap {
                        if case .saveRecord(let id) = $0 { return id.recordName }
                        return nil
                    })
                },
                save: { rooms, revision in
                    await run.session.save(rooms, revision: revision, to: self.localStore)
                }
            )
            switch result {
            case .applied(let changed) where run.session.isActive:
                reKeyDuringRepair(records: records, run: run)
                if changed { await onRemoteChange?() }
            case .failed where run.session.isActive:
                // Keep the last committed checkpoint. Later stateUpdate events from this
                // engine must not advance past an unapplied edit or trigger a repair upload.
                stop(accountChangeFrom: syncEngine, previousAccount: nil)
            default:
                break
            }

        case .sentRecordZoneChanges(let sent):
            let coordinator = PersistentSyncRetryCoordinator.shared
            for id in sent.deletedRecordIDs {
                run.session.retryRecords[id] = nil
                if let revision = run.session.acknowledgeDelete(key: id.recordName) {
                    coordinator.markFavoriteZoneDeleteComplete(stableKey: id.recordName, revision: revision)
                } else if let newer = coordinator.pendingFavoriteZoneDeleteIntents().first(where: { $0.stableKey == id.recordName }) {
                    // CKSyncEngine tracks record IDs, so a successful old delete can also
                    // remove the newer same-ID pending change from its list.
                    run.session.queueDelete(key: newer.stableKey, revision: newer.revision)
                    syncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
                }
            }
            if !sent.failedRecordSaves.isEmpty || !sent.failedRecordDeletes.isEmpty {
                Logger.warning("有收藏暂未同步到 iCloud", category: .general)
            }
            await reconcileSaves(sent, run: run)

        case .didFetchChanges:
            if run.needsRepair, !run.session.repairFinished {
                run.session.repairFinished = true
                lifecycle.withLock { state in
                    if state.run?.engine === syncEngine { UserDefaults.standard.set(true, forKey: Self.reKeyRepairKey) }
                }
            }

        default: break
        }
    }

    @MainActor public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard let run, run.engine === syncEngine, await hasVerifiedOwner(run) else { return nil }
        let rooms = await localStore.load()
        guard run.session.isActive else { return nil }
        let byKey = Dictionary(rooms.map { (AppFavoriteModel.favoriteUniqueKey(for: $0), $0) },
                               uniquingKeysWith: { _, latest in latest })
        // A local-only re-add can outlive a delete in the serialized CloudKit checkpoint.
        // A re-key cleanup has no remaining local member under its old record name.
        let restored = syncEngine.state.pendingRecordZoneChanges.compactMap { change -> CKRecord.ID? in
            guard case .deleteRecord(let id) = change, byKey[id.recordName] != nil,
                  !PersistentSyncRetryCoordinator.shared.isFavoriteRemovalPending(stableKey: id.recordName)
            else { return nil }
            return id
        }
        if !restored.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: restored.map { .deleteRecord($0) })
            syncEngine.state.add(pendingRecordZoneChanges: restored.map { .saveRecord($0) })
        }
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        // Capture revisions when choosing the pending changes, before recordProvider can suspend.
        run.session.beginSendingDeletes(keys: pending.compactMap {
            if case .deleteRecord(let id) = $0 { return id.recordName }
            return nil
        })
        let retryRecords = run.session.retryRecords
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { id in
            guard run.session.isActive, var room = byKey[id.recordName] else { return nil }
            let record = retryRecords[id] ?? CKRecord(recordType: Self.recordType, recordID: id)
            if room.identityUpdatedAt == nil { room.identityUpdatedAt = Date() }
            FavoriteService.write(room, to: record)
            return record
        }
        guard run.session.isActive, let batch else { return nil }
        run.session.sendingVersions = Dictionary(uniqueKeysWithValues: batch.recordsToSave.map {
            ($0.recordID, byKey[$0.recordID.recordName]?.identityUpdatedAt ?? .distantPast)
        })
        return batch
    }
}
