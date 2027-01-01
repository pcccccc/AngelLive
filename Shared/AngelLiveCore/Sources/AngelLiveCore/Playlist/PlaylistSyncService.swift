//
//  PlaylistSyncService.swift
//  AngelLiveCore
//
//  播放列表实例的 iCloud 同步。整份「实例 + 删除墓碑」存为私有库中的一条记录，
//  各端拉取 → 合并 → 以 change tag 条件写回；冲突时重新拉取合并。
//

import CloudKit
import Foundation
import Security

// MARK: - 合并

enum PlaylistSyncMerge {
    /// 逐个实例按时间戳取最新：实例取 updatedAt，删除取墓碑时间；时间相同时删除优先。
    /// 实例 ID 不变，收藏与历史挂在 `playlist:<UUID>` 上，跨设备保持可用。
    static func merge(_ local: PlaylistInstanceSnapshot, _ remote: PlaylistInstanceSnapshot) -> PlaylistInstanceSnapshot {
        enum Candidate {
            case live(PlaylistInstance)
            case deleted(Date)

            var date: Date {
                switch self {
                case .live(let instance): instance.updatedAt
                case .deleted(let date): date
                }
            }
        }

        func newer(_ lhs: Candidate?, _ rhs: Candidate?) -> Candidate? {
            guard let lhs else { return rhs }
            guard let rhs else { return lhs }
            if lhs.date != rhs.date { return lhs.date > rhs.date ? lhs : rhs }
            if case .deleted = lhs { return lhs }
            return rhs
        }

        func candidates(_ snapshot: PlaylistInstanceSnapshot) -> [UUID: Candidate] {
            var result: [UUID: Candidate] = [:]
            for instance in snapshot.instances {
                result[instance.id] = newer(result[instance.id], .live(instance))
            }
            for (id, date) in snapshot.tombstones {
                result[id] = newer(result[id], .deleted(date))
            }
            return result
        }

        let localCandidates = candidates(local)
        let remoteCandidates = candidates(remote)

        // 保持顺序：先本地顺序，再远端新增。
        var order: [UUID] = []
        var seen = Set<UUID>()
        for id in local.instances.map(\.id) + remote.instances.map(\.id) where seen.insert(id).inserted {
            order.append(id)
        }

        var instances: [PlaylistInstance] = []
        var tombstones: [UUID: Date] = [:]
        for id in Set(localCandidates.keys).union(remoteCandidates.keys) {
            switch newer(localCandidates[id], remoteCandidates[id]) {
            case .live(let instance)?:
                instances.append(instance)
            case .deleted(let date)?:
                tombstones[id] = date
            case nil:
                break
            }
        }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        instances.sort { (rank[$0.id] ?? .max, $0.createdAt) < (rank[$1.id] ?? .max, $1.createdAt) }
        return PlaylistInstanceSnapshot(instances: instances, tombstones: tombstones)
    }
}

// MARK: - 云端存储

struct PlaylistCloudPayload: Sendable {
    let snapshot: PlaylistInstanceSnapshot
    /// 不透明的版本标识，用于条件写入。nil 表示云端尚无记录。
    let version: CKRecord?
}

enum PlaylistCloudWriteResult: Sendable {
    case saved
    case conflict
}

protocol PlaylistCloudStoring: Sendable {
    func fetch() async throws -> PlaylistCloudPayload
    func save(_ snapshot: PlaylistInstanceSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult
}

struct CloudKitPlaylistStore: PlaylistCloudStoring {
    static let containerIdentifier = "iCloud.icloud.dev.igod.simplelive"
    static let recordType = "playlist_instances"
    static let recordName = "user_playlist_instances"
    static let payloadField = "payload"
    static let updatedAtField = "updated_at"

    private let database: CKDatabase
    private let recordID: CKRecord.ID

    init(database: CKDatabase, accountScope: String) {
        self.database = database
        // 使用既有默认 Zone，写入目标始终是本轮已核验的 owner。
        let zoneID = CKRecordZone.ID(zoneName: CKRecordZone.ID.defaultZoneName, ownerName: accountScope)
        self.recordID = CKRecord.ID(recordName: Self.recordName, zoneID: zoneID)
    }

    func fetch() async throws -> PlaylistCloudPayload {
        do {
            let record = try await database.record(for: recordID)
            guard record.recordID == recordID else { throw CKError(.permissionFailure) }
            guard let data = record[Self.payloadField] as? Data else {
                return PlaylistCloudPayload(snapshot: .empty, version: record)
            }
            return PlaylistCloudPayload(snapshot: try PlaylistInstanceSnapshot.decode(data), version: record)
        } catch let error as CKError where error.code == .unknownItem {
            return PlaylistCloudPayload(snapshot: .empty, version: nil)
        }
    }

    func save(_ snapshot: PlaylistInstanceSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult {
        try Task.checkCancellation()
        if let version, version.recordID != recordID {
            throw CKError(.permissionFailure)
        }
        let record = version ?? CKRecord(recordType: Self.recordType, recordID: recordID)
        record[Self.payloadField] = try JSONEncoder().encode(snapshot) as NSData
        record[Self.updatedAtField] = Date() as NSDate
        do {
            // 默认保存策略只在 change tag 一致时写入，其他设备先写时返回冲突。
            try Task.checkCancellation()
            _ = try await database.save(record)
            return .saved
        } catch let error as CKError where error.code == .serverRecordChanged {
            return .conflict
        }
    }
}

private struct PlaylistCloudSession: Sendable {
    let scope: String
    let store: any PlaylistCloudStoring
}

private actor PlaylistCloudAccount {
    // 保留容器以接收 CKAccountChanged，等到实际同步时再初始化。
    private var container: CKContainer?

    func currentSession() async throws -> PlaylistCloudSession {
        #if os(macOS)
        guard LivePersistentSyncRetryExecutor.hasCloudKitContainerEntitlement else {
            throw CKError(.missingEntitlement)
        }
        #endif
        if container == nil {
            container = CKContainer(identifier: CloudKitPlaylistStore.containerIdentifier)
        }
        guard let container else { throw CKError(.badContainer) }
        let scope = try await container.userRecordID().recordName
        return PlaylistCloudSession(
            scope: scope,
            store: CloudKitPlaylistStore(database: container.privateCloudDatabase, accountScope: scope)
        )
    }
}

private struct PlaylistSyncAccountKeychain: PlaylistInstancePersistence {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.angellive.playlists",
         kSecAttrAccount as String: "sync-account",
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    func load() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw PlaylistInstanceError.storage }
        return data
    }

    func save(_ data: Data) throws {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw PlaylistInstanceError.storage }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw PlaylistInstanceError.storage }
    }
}

private final class PlaylistSyncObservers {
    let center: NotificationCenter
    var localChanges: (any NSObjectProtocol)?
    var accountChanges: (any NSObjectProtocol)?
    var foreground: [any NSObjectProtocol] = []

    init(center: NotificationCenter) {
        self.center = center
    }

    deinit {
        if let localChanges { center.removeObserver(localChanges) }
        if let accountChanges { center.removeObserver(accountChanges) }
        for observer in foreground { center.removeObserver(observer) }
    }
}

// MARK: - 同步服务

public actor PlaylistSyncService {
    public static let shared: PlaylistSyncService = {
        let account = PlaylistCloudAccount()
        return PlaylistSyncService(
            store: .shared,
            isEnabled: { PlatformCredentialSyncService.iCloudSyncSettingEnabled },
            currentSession: { try await account.currentSession() },
            accountBinding: PlaylistSyncAccountKeychain(),
            notificationCenter: .default
        )
    }()

    public enum Outcome: Sendable, Equatable {
        case disabled
        case synced(changedLocally: Bool)
        case skipped
        case failed(String)
    }

    private static let maxConflictRetries = 3

    /// 共用列表的归属守护，不把节目源上传到与列表所有者不同的账号。
    func permitsGuideSync(scope: String) throws -> Bool {
        switch try loadAccountBinding() {
        case .owner(let owner): owner == scope
        case .requiresVerification: false
        case nil: true
        }
    }

    private enum AccountBinding: Codable, Equatable {
        case owner(String)
        case requiresVerification
    }

    private struct Run {
        let id: UUID
        let task: Task<Outcome, Never>
    }

    private enum SyncTrigger {
        case explicit
        case localChange
        case foreground
    }

    private static let defaultForegroundCooldown: TimeInterval = 30

    private let store: PlaylistInstanceStore
    private let isEnabled: @Sendable () -> Bool
    private let currentSession: @Sendable () async throws -> PlaylistCloudSession
    private let accountBinding: any PlaylistInstancePersistence
    private let observers: PlaylistSyncObservers
    private let now: @Sendable () -> Date
    private let foregroundCooldown: TimeInterval
    private var running: Run?
    private var pendingRerun = false
    private var lastSuccessfulSyncAt: Date?
    private var protectUnboundSnapshot = false

    init(
        store: PlaylistInstanceStore,
        cloud: any PlaylistCloudStoring,
        isEnabled: @escaping @Sendable () -> Bool,
        currentAccountScope: @escaping @Sendable () async throws -> String = { "fixture-account" },
        accountBinding: any PlaylistInstancePersistence = PlaylistInstanceMemoryPersistence(),
        notificationCenter: NotificationCenter = .default,
        now: @escaping @Sendable () -> Date = Date.init,
        foregroundCooldown: TimeInterval = 30
    ) {
        self.init(
            store: store,
            isEnabled: isEnabled,
            currentSession: { PlaylistCloudSession(scope: try await currentAccountScope(), store: cloud) },
            accountBinding: accountBinding,
            notificationCenter: notificationCenter,
            now: now,
            foregroundCooldown: foregroundCooldown
        )
    }

    private init(
        store: PlaylistInstanceStore,
        isEnabled: @escaping @Sendable () -> Bool,
        currentSession: @escaping @Sendable () async throws -> PlaylistCloudSession,
        accountBinding: any PlaylistInstancePersistence,
        notificationCenter: NotificationCenter,
        now: @escaping @Sendable () -> Date = Date.init,
        foregroundCooldown: TimeInterval = 30
    ) {
        self.store = store
        self.isEnabled = isEnabled
        self.currentSession = currentSession
        self.accountBinding = accountBinding
        self.observers = PlaylistSyncObservers(center: notificationCenter)
        self.now = now
        self.foregroundCooldown = foregroundCooldown
    }

    /// 宿主启动时调用：立即同步一次，并在本地增删改后自动同步。
    public func start() {
        guard observers.localChanges == nil else { return }
        if self === Self.shared {
            Task { await PlaylistGuideSyncService.shared.start() }
        }
        observeAccountChanges()
        observers.localChanges = observers.center.addObserver(
            forName: .playlistInstancesDidChange,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            // 同步自身写入的变更不再触发同步，避免循环。
            let source = notification.userInfo?[Notification.Name.playlistChangeSourceKey] as? String
            guard source != PlaylistInstanceStore.syncChangeSource, let self else { return }
            Task { await self.sync(trigger: .localChange) }
        }
        // 回到前台时拉取其他设备的改动。用系统通知名字符串，Core 不依赖 UIKit/AppKit。
        for name in ["UIApplicationDidBecomeActiveNotification", "NSApplicationDidBecomeActiveNotification"] {
            observers.foreground.append(observers.center.addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.sync(trigger: .foreground) }
            })
        }
        Task { await self.sync(trigger: .foreground) }
    }

    /// 合并同一时间的多次触发：进行中时仅本地改动/显式调用追加一次重跑，前台唤醒直接复用当前同步。
    @discardableResult
    public func sync() async -> Outcome {
        await sync(trigger: .explicit)
    }

    @discardableResult
    private func sync(trigger: SyncTrigger) async -> Outcome {
        observeAccountChanges()
        if let running {
            if trigger != .foreground {
                pendingRerun = true
            }
            return await running.task.value
        }
        if trigger == .foreground,
           let lastSuccessfulSyncAt,
           now().timeIntervalSince(lastSuccessfulSyncAt) < foregroundCooldown {
            return .synced(changedLocally: false)
        }
        let id = UUID()
        let task = Task { await self.performSync(runID: id) }
        running = Run(id: id, task: task)
        let outcome = await task.value
        guard running?.id == id else { return .skipped }
        running = nil
        if case .synced = outcome {
            lastSuccessfulSyncAt = now()
        }
        if pendingRerun {
            pendingRerun = false
            return await sync(trigger: .localChange)
        }
        return outcome
    }

    private func observeAccountChanges() {
        guard observers.accountChanges == nil else { return }
        observers.accountChanges = observers.center.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
            Task { await self?.accountDidChange() }
        }
    }

    func accountDidChange() {
        running?.task.cancel()
        running = nil
        pendingRerun = false
        lastSuccessfulSyncAt = nil
        guard store.snapshot() != .empty else { return }
        // 即使钥匙串暂时不可用，本进程也不能将旧快照认领给后来出现的账号。
        protectUnboundSnapshot = true
        do {
            _ = try loadAccountBinding()
        } catch {
            Logger.warning("Playlist iCloud account binding could not be read or saved", category: .general)
        }
    }

    private func loadAccountBinding() throws -> AccountBinding? {
        if let data = try accountBinding.load() {
            return try JSONDecoder().decode(AccountBinding.self, from: data)
        }
        guard protectUnboundSnapshot else { return nil }
        try saveAccountBinding(.requiresVerification)
        return .requiresVerification
    }

    private func saveAccountBinding(_ value: AccountBinding) throws {
        try accountBinding.save(JSONEncoder().encode(value))
    }

    private func canContinue(_ runID: UUID) -> Bool {
        running?.id == runID && !Task.isCancelled && isEnabled()
    }

    private func verifyAccount(_ expected: String, runID: UUID) async throws -> Bool {
        guard canContinue(runID) else { return false }
        let current = try await currentSession().scope
        guard canContinue(runID) else { return false }
        guard current == expected else {
            accountDidChange()
            return false
        }
        return true
    }

    private func performSync(runID: UUID) async -> Outcome {
        // 首次解锁后可重试本地读取，关闭云同步也能恢复本地目录。
        await store.warmUp()
        guard isEnabled() else { return .disabled }
        guard canContinue(runID) else { return .skipped }
        var changedLocally = false
        do {
            let session = try await currentSession()
            guard canContinue(runID), let initialLocal = store.snapshot() else { return .skipped }
            let owner = AccountBinding.owner(session.scope)
            var binding = try loadAccountBinding()
            if case .owner(let scope)? = binding, scope != session.scope {
                pendingRerun = false
                return .skipped
            }
            // 首次核验保留既有同步语义。发生过账号变化且无法证明旧快照归属时，先比对云端。
            if binding == nil || (binding == .requiresVerification && initialLocal == .empty) {
                try saveAccountBinding(owner)
                binding = owner
            }

            for _ in 0..<Self.maxConflictRetries {
                guard let local = store.snapshot() else { return .skipped }
                let remote = try await session.store.fetch()
                guard try await verifyAccount(session.scope, runID: runID) else { return .skipped }
                if binding == .requiresVerification {
                    guard remote.snapshot == local, remote.version != nil else { return .skipped }
                    try saveAccountBinding(owner)
                    binding = owner
                }
                let merged = PlaylistSyncMerge.merge(local, remote.snapshot)

                if merged != local {
                    guard try store.applySynced(merged, expected: local) else {
                        // 本地刚有新改动，重新合并。
                        continue
                    }
                    changedLocally = true
                    await afterLocalChange(old: local, new: merged)
                }
                guard canContinue(runID) else { return .skipped }
                if merged == remote.snapshot, remote.version != nil || merged == .empty {
                    return .synced(changedLocally: changedLocally)
                }
                guard try await verifyAccount(session.scope, runID: runID) else { return .skipped }
                guard store.snapshot() == merged else { continue }
                let result = try await session.store.save(merged, over: remote.version)
                guard canContinue(runID) else { return .skipped }
                switch result {
                case .saved:
                    return .synced(changedLocally: changedLocally)
                case .conflict:
                    continue
                }
            }
            return .failed("同步冲突，请稍后重试。")
        } catch {
            guard canContinue(runID) else { return .skipped }
            if let error = error as? CKError, error.code == .notAuthenticated {
                accountDidChange()
                return .skipped
            }
            let message = SyncError.from(error).displayText
            Logger.warning("Playlist iCloud sync failed: \(type(of: error))", category: .general)
            return .failed(message)
        }
    }

    /// 远端带来的删除清缓存，新增或改图标的实例预取图标。
    private func afterLocalChange(old: PlaylistInstanceSnapshot, new: PlaylistInstanceSnapshot) async {
        let remaining = Set(new.instances.map(\.id))
        for instance in old.instances where !remaining.contains(instance.id) {
            guard !Task.isCancelled else { return }
            await PlaylistPlatformService.shared.removeCache(instanceID: instance.id)
        }
        for instance in new.instances {
            guard !Task.isCancelled else { return }
            if let iconURL = instance.iconURL, PlaylistIconCache.cachedFileURL(for: instance) == nil {
                await PlaylistIconCache.fetch(iconURL: iconURL)
            }
        }
    }
}
