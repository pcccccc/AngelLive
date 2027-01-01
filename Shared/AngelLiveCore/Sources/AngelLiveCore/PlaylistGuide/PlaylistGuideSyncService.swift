import CloudKit
import Foundation

struct GuideCloudPayload: Sendable {
    let snapshot: GuideSettingsSnapshot
    let version: CKRecord?
}

protocol GuideCloudStoring: Sendable {
    func fetch() async throws -> GuideCloudPayload
    func save(_ value: GuideSettingsSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult
}

struct CloudKitGuideStore: GuideCloudStoring {
    static let recordType = "playlist_guide_settings"
    static let recordName = "user_playlist_guide_settings"
    let database: CKDatabase
    let recordID: CKRecord.ID

    init(database: CKDatabase, scope: String) {
        self.database = database
        let zone = CKRecordZone.ID(zoneName: CKRecordZone.ID.defaultZoneName, ownerName: scope)
        recordID = .init(recordName: Self.recordName, zoneID: zone)
    }

    func fetch() async throws -> GuideCloudPayload {
        do {
            let record = try await database.record(for: recordID)
            guard record.recordID == recordID, record.recordType == Self.recordType,
                  (record["schemaVersion"] as? NSNumber)?.intValue == 1,
                  let data = record["payload"] as? Data else { throw GuideSettingsError.unsupportedSchema }
            return try GuideCloudPayload(snapshot: .decode(data), version: record)
        } catch let error as CKError where error.code == .unknownItem {
            return GuideCloudPayload(snapshot: .empty, version: nil)
        }
    }

    func save(_ value: GuideSettingsSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult {
        let record = version ?? CKRecord(recordType: Self.recordType, recordID: recordID)
        guard record.recordID == recordID, record.recordType == Self.recordType else {
            throw CKError(.permissionFailure)
        }
        record["payload"] = try JSONEncoder().encode(value) as NSData
        record["schemaVersion"] = NSNumber(value: value.schemaVersion)
        record["updated_at"] = Date() as NSDate
        try Task.checkCancellation()
        do {
            // 使用刚读取的带 change tag 的版本，默认条件保存。
            _ = try await database.save(record)
            return .saved
        } catch let error as CKError where error.code == .serverRecordChanged {
            return .conflict
        }
    }
}

struct GuideCloudSession: Sendable {
    let scope: String
    let cloud: any GuideCloudStoring
}

private actor GuideCloudAccount {
    private var container: CKContainer?

    func session() async throws -> GuideCloudSession {
        #if os(macOS)
        guard LivePersistentSyncRetryExecutor.hasCloudKitContainerEntitlement else {
            throw CKError(.missingEntitlement)
        }
        #endif
        if container == nil { container = CKContainer(identifier: CloudKitPlaylistStore.containerIdentifier) }
        guard let container else { throw CKError(.badContainer) }
        let scope = try await container.userRecordID().recordName
        guard try await PlaylistSyncService.shared.permitsGuideSync(scope: scope) else {
            throw GuideSettingsError.accountChanged
        }
        return GuideCloudSession(scope: scope, cloud: CloudKitGuideStore(database: container.privateCloudDatabase, scope: scope))
    }
}

private final class GuideSyncObservers {
    let center: NotificationCenter
    var tokens: [any NSObjectProtocol] = []

    init(_ center: NotificationCenter) { self.center = center }
    deinit { for token in tokens { center.removeObserver(token) } }

    func observe(_ name: Notification.Name, _ body: @escaping @Sendable (Notification) -> Void) {
        tokens.append(center.addObserver(forName: name, object: nil, queue: nil, using: body))
    }
}

public actor PlaylistGuideSyncService {
    public typealias Outcome = PlaylistSyncService.Outcome
    public static let shared: PlaylistGuideSyncService = {
        let account = GuideCloudAccount()
        return PlaylistGuideSyncService(
            store: .shared, binding: PlaylistInstanceKeychain(account: "guide-sync-account-v1"),
            enabled: { PlatformCredentialSyncService.iCloudSyncSettingEnabled },
            session: { try await account.session() }
        )
    }()

    private enum Binding: Codable, Equatable { case owner(String), requiresVerification }
    private let store: GuideSettingsStore
    private let binding: any PlaylistInstancePersistence
    private let enabled: @Sendable () -> Bool
    private let session: @Sendable () async throws -> GuideCloudSession
    private let now: @Sendable () -> Date
    private let observers: GuideSyncObservers
    private var running: (id: UUID, task: Task<Outcome, Never>)?
    private var rerun = false
    private var lastSuccess: Date?
    private var protectUnbound = false
    private var started = false

    init(store: GuideSettingsStore, binding: any PlaylistInstancePersistence,
         notifications: NotificationCenter = .default, now: @escaping @Sendable () -> Date = Date.init,
         enabled: @escaping @Sendable () -> Bool, session: @escaping @Sendable () async throws -> GuideCloudSession) {
        self.store = store
        self.binding = binding
        self.enabled = enabled
        self.session = session
        self.now = now
        observers = GuideSyncObservers(notifications)
    }

    public func start() {
        guard !started else { return }
        started = true
        observeAccount()
        observers.observe(.playlistGuideSettingsDidChange) { [weak self, store] note in
            guard note.object as? GuideSettingsStore === store,
                  note.userInfo?[Notification.Name.playlistChangeSourceKey] as? String != PlaylistInstanceStore.syncChangeSource
            else { return }
            Task { await self?.sync() }
        }
        // 也观察旧客户端在列表记录写入的删除。即使关闭云开关也要在本地记录。
        observers.observe(.playlistInstancesDidChange) { [weak self] _ in
            Task { await self?.sync() }
        }
        for name in ["UIApplicationDidBecomeActiveNotification", "NSApplicationDidBecomeActiveNotification"] {
            observers.observe(.init(name)) { [weak self] _ in
                Task { await self?.sync(foreground: true) }
            }
        }
        Task { await sync(foreground: true) }
    }

    private func observeAccount() {
        guard observers.tokens.isEmpty else { return }
        observers.observe(.CKAccountChanged) { [weak self] _ in
            Task { await self?.accountDidChange() }
        }
    }

    func accountDidChange() async {
        running?.task.cancel()
        running = nil
        rerun = false
        lastSuccess = nil
        protectUnbound = true
        await store.setAccessible(false)
        do {
            if try await store.snapshot() != .empty { _ = try readBinding() }
        } catch {
            Logger.warning("Guide account verification deferred", category: .general)
        }
    }

    private func readBinding() throws -> Binding? {
        if let data = try binding.load() { return try JSONDecoder().decode(Binding.self, from: data) }
        if protectUnbound {
            try binding.save(JSONEncoder().encode(Binding.requiresVerification))
            return .requiresVerification
        }
        return nil
    }

    @discardableResult
    public func sync(foreground: Bool = false) async -> Outcome {
        observeAccount()
        if let running {
            if !foreground { rerun = true }
            return await running.task.value
        }
        if foreground, enabled(), let lastSuccess, (0..<30).contains(now().timeIntervalSince(lastSuccess)) {
            return .synced(changedLocally: false)
        }
        let id = UUID()
        let task = Task { await perform(id) }
        running = (id, task)
        let result = await task.value
        guard running?.id == id else { return .skipped }
        running = nil
        if case .synced = result { lastSuccess = now() }
        if rerun {
            rerun = false
            return await sync()
        }
        return result
    }

    private func check(_ id: UUID) throws {
        guard running?.id == id, !Task.isCancelled, enabled() else { throw CancellationError() }
    }

    private func verify(_ scope: String, _ id: UUID) async throws {
        try check(id)
        guard try await session().scope == scope else { throw GuideSettingsError.accountChanged }
        try check(id)
    }

    private func perform(_ id: UUID) async -> Outcome {
        do {
            let initial = try await store.snapshot()
            guard enabled() else { return .disabled }
            try check(id)
            let target = try await session()
            try check(id)
            var ownership = try readBinding()
            let owner = Binding.owner(target.scope)
            if case .owner = ownership, ownership != owner { throw GuideSettingsError.accountChanged }
            if ownership == nil || (ownership == .requiresVerification && initial == .empty) {
                try binding.save(JSONEncoder().encode(owner))
                ownership = owner
            }
            var changed = false
            for _ in 0..<3 {
                let local = try await store.snapshot()
                try check(id)
                let remote = try await target.cloud.fetch()
                try await verify(target.scope, id)
                if ownership == .requiresVerification {
                    guard remote.version != nil, remote.snapshot == local else { return .skipped }
                    try binding.save(JSONEncoder().encode(owner))
                    ownership = owner
                }
                protectUnbound = false
                await store.setAccessible(true, owner: target.scope)
                let merged = local.merging(remote.snapshot)
                try check(id)
                guard try await store.apply(merged, expected: local) else { continue }
                changed = changed || merged != local
                try check(id)
                if merged == remote.snapshot, remote.version != nil || merged == .empty {
                    return .synced(changedLocally: changed)
                }
                try await verify(target.scope, id)
                guard try await store.snapshot() == merged else { continue }
                try check(id)
                let result = try await target.cloud.save(merged, over: remote.version)
                try await verify(target.scope, id)
                if case .saved = result { return .synced(changedLocally: changed) }
            }
            return .failed("节目源同步冲突，请稍后重试。")
        } catch is CancellationError {
            return .skipped
        } catch {
            guard running?.id == id, !Task.isCancelled else { return .skipped }
            if (error as? GuideSettingsError) == .accountChanged || (error as? CKError)?.code == .notAuthenticated {
                await accountDidChange()
                return .skipped
            }
            return .failed("节目源同步失败，请稍后重试。")
        }
    }
}
