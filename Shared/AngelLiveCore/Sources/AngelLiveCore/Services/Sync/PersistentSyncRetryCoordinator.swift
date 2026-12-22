import CloudKit
import CryptoKit
import Foundation
#if os(macOS)
import Security
#endif

public struct LegacyFavoriteIdentity: Codable, Sendable, Equatable {
    public enum Field: String, Codable, Sendable {
        case userID
        case roomID
    }

    public let namespace: String
    public let stableKey: String
    public let field: Field
    public let value: String

    public init(namespace: String, stableKey: String, field: Field, value: String) {
        self.namespace = namespace
        self.stableKey = stableKey
        self.field = field
        self.value = value
    }

    init(room: LiveModel) {
        let userID = room.userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let roomID = room.roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = PlatformHostBehavior.favoriteIdentityKey(for: room.liveType)
        let usesUserID = identity == .userId
            && !userID.isEmpty
            && userID != "0"
        self.init(
            namespace: room.liveType.rawValue,
            stableKey: AppFavoriteModel.favoriteUniqueKey(for: room, identityKey: identity),
            field: usesUserID ? .userID : .roomID,
            value: usesUserID ? userID : roomID
        )
    }
}

struct SyncSessionVersion: Codable, Sendable, Equatable {
    let metadataRevision: String
    let updatedAt: Date?
    let state: PlatformSessionState?
    let isPresent: Bool
}

struct PersistentSyncRetryMetadata: Codable, Sendable, Equatable {
    enum Domain: String, Codable, Sendable {
        case favoriteLegacyDelete
        case credentialUpload
        case credentialDownload
        case pluginSources
    }

    enum Operation: Codable, Sendable, Equatable {
        case favoriteLegacyDelete(LegacyFavoriteIdentity)
        case credentialUpload(pluginID: String, version: SyncSessionVersion)
        case credentialDownload(pluginID: String, version: SyncSessionVersion)
        case pluginSources(revision: UInt64, digest: String)
    }

    var revision: UUID
    var accountScope: String?
    var domain: Domain
    var itemID: String
    var operation: Operation
    var businessVersion: String
    var attempt: Int
    var notBefore: Date
    var lastError: SyncError?
    var paused: Bool
}

struct FavoriteRemovalIntent: Codable, Sendable, Equatable {
    var identity: LegacyFavoriteIdentity
    var revision: UUID
    var accountScope: String?
    var legacyComplete: Bool
    var zoneDeleteComplete: Bool
}

private struct PersistentSyncRetryState: Codable, Sendable, Equatable {
    var operations: [PersistentSyncRetryMetadata] = []
    var favoriteRemovals: [FavoriteRemovalIntent] = []
    var membershipRevision: UInt64 = 0
}

enum PersistentSyncExecutionResult: Sendable, Equatable {
    case complete
    case paused
}

protocol PersistentSyncRetryExecuting: Sendable {
    func currentAccountScope() async throws -> String
    func deleteLegacyFavorite(
        identity: LegacyFavoriteIdentity,
        shouldContinue: @escaping @Sendable () async -> Bool
    ) async throws
    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult
}

struct LivePersistentSyncRetryExecutor: PersistentSyncRetryExecuting {
    func currentAccountScope() async throws -> String {
        try await Self.cloudContainer().userRecordID().recordName
    }

    /// CKContainer can trap before returning an error in an unsigned macOS process.
    /// Only call this factory when a sync operation actually needs the container.
    static func cloudContainer(identifier: String = CloudKitPlaylistStore.containerIdentifier) throws -> CKContainer {
        #if os(macOS)
        guard hasCloudKitContainerEntitlement(for: identifier) else { throw CKError(.missingEntitlement) }
        #endif
        return CKContainer(identifier: identifier)
    }

    #if os(macOS)
    static var hasCloudKitContainerEntitlement: Bool {
        hasCloudKitContainerEntitlement(for: CloudKitPlaylistStore.containerIdentifier)
    }

    static func hasCloudKitContainerEntitlement(for identifier: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let identifiers = SecTaskCopyValueForEntitlement(
                  task,
                  "com.apple.developer.icloud-container-identifiers" as CFString,
                  nil
              ) as? [String],
              let services = SecTaskCopyValueForEntitlement(
                  task,
                  "com.apple.developer.icloud-services" as CFString,
                  nil
              ) as? [String] else {
            return false
        }
        return services.contains("CloudKit") && identifiers.contains(identifier)
    }
    #endif

    func deleteLegacyFavorite(
        identity: LegacyFavoriteIdentity,
        shouldContinue: @escaping @Sendable () async -> Bool
    ) async throws {
        try await FavoriteService.deleteLegacyRecords(identity: identity, shouldContinue: shouldContinue)
    }

    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult {
        switch operation {
        case .favoriteLegacyDelete:
            // Legacy deletion requires the revision and permission check supplied by deleteLegacyFavorite.
            return .paused
        case .credentialUpload(let pluginID, let version):
            return try await PlatformCredentialSyncService.executePersistentUpload(
                pluginID: pluginID,
                expectedVersion: version
            )
        case .credentialDownload(let pluginID, let version):
            return try await PlatformCredentialSyncService.executePersistentDownload(
                pluginID: pluginID,
                expectedVersion: version
            )
        case .pluginSources(let revision, let digest):
            return try await PluginSourceSyncService.executePersistentSync(
                expectedRevision: revision,
                expectedDigest: digest
            )
        }
    }
}

private actor PersistentSyncRetryDisk {
    private let stateURL: URL

    init(url: URL) { stateURL = url }

    func load() -> PersistentSyncRetryState {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? PropertyListDecoder().decode(PersistentSyncRetryState.self, from: data) else {
            return .init()
        }
        return state
    }

    func save(_ state: PersistentSyncRetryState) throws {
        do {
            let data = try PropertyListEncoder().encode(state)
            try FileManager.default.createDirectory(
                at: stateURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: stateURL, options: .atomic)
        } catch {
            throw SyncError(
                code: (error as NSError).code,
                kind: .configuration,
                title: "无法保存同步重试",
                advice: "请检查设备存储空间后重试。",
                rawDescription: error.localizedDescription
            )
        }
    }
}

@MainActor
public final class PersistentSyncRetryCoordinator {
    public static let shared = PersistentSyncRetryCoordinator()

    private let executor: any PersistentSyncRetryExecuting
    private let disk: PersistentSyncRetryDisk
    private var pendingWrite: Task<Void, Error>?
    private let now: @Sendable () -> Date
    private let resumeFavoriteDeletes: @MainActor @Sendable ([(stableKey: String, revision: UUID)]) async -> Void
    private var state = PersistentSyncRetryState()
    private var initialRead: Task<PersistentSyncRetryState, Never>?
    private var needsWriteAfterRead = false
    private var credentialPolicySet = false
    // Only installed JS plugins enable credential and subscription retries.
    // Favorites may still need both deletion paths after the last plugin is removed.
    private var pluginSyncEnabled = false
    private var favoritesStarted = false
    private var favoriteRetriesEnabled: Bool
    private var hasActiveSync: Bool { pluginSyncEnabled || (favoritesStarted && favoriteRetriesEnabled) }
    private var credentialBackgroundRetriesEnabled = true
    private var verifiedAccountScope: String?
    private var accountEpoch = UUID()
    private struct RunningOperation {
        let revision: UUID
        let epoch: UUID
        let task: Task<Void, Never>
    }
    private var runningTasks: [String: RunningOperation] = [:]
    private var wakeTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var accountRetryAttempt = 0
    private var accountObserver: NSObjectProtocol?

    private convenience init() {
        #if os(tvOS)
        // 与收藏快照、CKSyncEngine state 使用相同的 tvOS 缓存目录。
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        let directory = base.appendingPathComponent("AngelLive", isDirectory: true)
        self.init(
            executor: LivePersistentSyncRetryExecutor(),
            stateURL: directory.appendingPathComponent("persistent-sync-retry-v1.plist"),
            now: Date.init,
            favoriteRetriesEnabled: AppFavoriteModel.storedFavoriteSyncEnabled(in: .standard),
            resumeFavoriteDeletes: { intents in
                let favoriteEngine = await Task.detached { FavoriteSyncEngine.shared }.value
                favoriteEngine.resumePendingDeletes(intents)
            }
        )
    }

    init(
        executor: any PersistentSyncRetryExecuting,
        stateURL: URL,
        now: @escaping @Sendable () -> Date,
        favoriteRetriesEnabled: Bool = true,
        resumeFavoriteDeletes: @escaping @MainActor @Sendable (
            [(stableKey: String, revision: UUID)]
        ) async -> Void = { _ in }
    ) {
        self.executor = executor
        self.disk = PersistentSyncRetryDisk(url: stateURL)
        self.now = now
        self.favoriteRetriesEnabled = favoriteRetriesEnabled
        self.resumeFavoriteDeletes = resumeFavoriteDeletes
        initialRead = Task { [disk] in await disk.load() }
        Task { [weak self] in await self?.prepare() }
        self.accountObserver = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.invalidateAccountEpoch()
            }
        }
    }

    isolated deinit {
        if let accountObserver {
            NotificationCenter.default.removeObserver(accountObserver)
        }
    }

    /// 首次磁盘读取期间可以登记凭证或订阅源操作。合并时以新操作为准，但不把
    /// 尚未核验账号时产生的操作重新指派给后续账号。收藏增删在读取完成后才处理墓碑。
    func prepare() async {
        guard let initialRead else { return }
        let restored = await initialRead.value
        guard self.initialRead != nil else { return }
        self.initialRead = nil
        let pending = state.operations
        state = restored
        if credentialPolicySet {
            applyCredentialPolicy()
        }
        for operation in pending { upsertOperation(operation) }
        if needsWriteAfterRead {
            needsWriteAfterRead = false
            persist()
        }
    }

    /// Pass plugin availability here. Native sources must never enable credential or subscription retries.
    public func setPluginSyncEnabled(_ enabled: Bool) {
        guard pluginSyncEnabled != enabled else { return }
        pluginSyncEnabled = enabled
        if enabled {
            requestResume()
        } else if hasActiveSync {
            // Removing the last plugin leaves the current account and its in-flight
            // favorite deletes intact. Only plugin operations lose authorization.
            for operation in state.operations where !canRun(operation.domain) {
                runningTasks[operationKey(operation)]?.task.cancel()
            }
            scheduleNextWake()
        } else {
            invalidateAccountEpoch()
        }
    }

    func startFavoriteSyncIfNeeded() {
        guard !favoritesStarted, favoriteRetriesEnabled else { return }
        favoritesStarted = true
        if !pluginSyncEnabled { requestResume() }
    }

    private func requestResume() {
        resumeTask?.cancel()
        resumeTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            await self?.resumePendingOperations()
        }
    }

    func setFavoriteRetriesEnabled(_ enabled: Bool) {
        guard favoriteRetriesEnabled != enabled else { return }
        favoriteRetriesEnabled = enabled
        if enabled {
            favoritesStarted = true
            if !pluginSyncEnabled { requestResume() }
            scheduleEligibleOperations(epoch: accountEpoch)
        } else {
            if !pluginSyncEnabled { invalidateAccountEpoch() }
            for operation in state.operations where operation.domain == .favoriteLegacyDelete {
                // Keep ownership until the cancelled task unwinds. A rapid re-enable retries
                // the same revision only after its previous attempt has finished.
                runningTasks[operationKey(operation)]?.task.cancel()
            }
            scheduleNextWake()
        }
    }

    private func canRun(_ domain: PersistentSyncRetryMetadata.Domain) -> Bool {
        switch domain {
        case .favoriteLegacyDelete: hasActiveSync && favoriteRetriesEnabled
        case .credentialUpload, .credentialDownload, .pluginSources: pluginSyncEnabled
        }
    }

    private func applyCredentialPolicy() {
        for index in state.operations.indices
        where state.operations[index].domain == .credentialUpload
            || state.operations[index].domain == .credentialDownload {
            state.operations[index].paused = !credentialBackgroundRetriesEnabled
        }
    }

    func setCredentialBackgroundRetriesEnabled(_ enabled: Bool) {
        credentialBackgroundRetriesEnabled = enabled
        credentialPolicySet = true
        applyCredentialPolicy()
        if !enabled {
            let keys = runningTasks.keys.filter {
                $0.hasPrefix("credentialUpload|") || $0.hasPrefix("credentialDownload|")
            }
            for key in keys {
                runningTasks.removeValue(forKey: key)?.task.cancel()
            }
        }
        persist()
        if enabled { scheduleEligibleOperations(epoch: accountEpoch) }
        scheduleNextWake()
    }

    public func resumePendingOperations() async {
        guard hasActiveSync else { return }
        let epoch = accountEpoch
        await prepare()
        guard hasActiveSync, epoch == accountEpoch else { return }
        do {
            let scope = try await executor.currentAccountScope()
            guard hasActiveSync, epoch == accountEpoch else { return }
            verifiedAccountScope = scope
            accountRetryAttempt = 0
            for index in state.operations.indices where state.operations[index].accountScope == scope {
                let domain = state.operations[index].domain
                let isCredential = domain == .credentialUpload || domain == .credentialDownload
                if canRun(domain), !isCredential || credentialBackgroundRetriesEnabled {
                    state.operations[index].paused = false
                }
            }
            persist()
            try await flush()
            guard hasActiveSync, epoch == accountEpoch, scope == verifiedAccountScope else { return }
            scheduleEligibleOperations(epoch: epoch)
            let deletes = pendingFavoriteZoneDeleteIntents()
            if !deletes.isEmpty {
                await resumeFavoriteDeletes(deletes)
            }
        } catch {
            guard epoch == accountEpoch else { return }
            verifiedAccountScope = nil
            let syncError = SyncError.from(error)
            guard hasActiveSync, epoch == accountEpoch, syncError.isRetryable else { return }
            accountRetryAttempt += 1
            let delay = Self.accountRetryDelay(attempt: accountRetryAttempt, error: syncError)
            resumeTask?.cancel()
            resumeTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                await self.resumePendingOperations()
            }
        }
    }

    var isPluginSyncEnabled: Bool { pluginSyncEnabled }

    @discardableResult
    func recordFavoriteRemoval(_ room: LiveModel) async throws -> UUID? {
        startFavoriteSyncIfNeeded()
        await prepare()
        guard canRun(.favoriteLegacyDelete) else { return nil }
        let identity = LegacyFavoriteIdentity(room: room)
        let revision = UUID()
        let previous = state.favoriteRemovals.first { $0.identity.stableKey == identity.stableKey }
        let previousOperation = previous.flatMap { operation(revision: $0.revision) }
        state.membershipRevision &+= 1
        state.favoriteRemovals.removeAll { $0.identity.stableKey == identity.stableKey }
        state.favoriteRemovals.append(.init(
            identity: identity,
            revision: revision,
            accountScope: verifiedAccountScope,
            legacyComplete: false,
            zoneDeleteComplete: false
        ))
        upsertOperation(.init(
            revision: revision,
            accountScope: verifiedAccountScope,
            domain: .favoriteLegacyDelete,
            itemID: favoriteItemID(identity),
            operation: .favoriteLegacyDelete(identity),
            businessVersion: revision.uuidString,
            attempt: 0,
            notBefore: now(),
            lastError: nil,
            paused: false
        ))
        persist()
        do {
            try await flush()
        } catch {
            // 未落盘的删除不能在下次成功保存其他操作时复活。只撤回自己的版本。
            if let index = state.favoriteRemovals.firstIndex(where: { $0.revision == revision }) {
                state.favoriteRemovals.remove(at: index)
                state.operations.removeAll { $0.revision == revision }
                if let previous { state.favoriteRemovals.append(previous) }
                if let previousOperation { upsertOperation(previousOperation) }
                state.membershipRevision &+= 1
            }
            throw error
        }
        scheduleEligibleOperations(epoch: accountEpoch)
        return revision
    }

    func recordFavoriteAddition(_ room: LiveModel) async throws {
        try await recordFavoriteAdditions([room])
    }

    func recordFavoriteAdditions(_ rooms: [LiveModel], pendingOnly: Bool = false) async throws {
        await prepare()
        guard !rooms.isEmpty else { return }
        if pendingOnly && state.favoriteRemovals.isEmpty { return }
        let keys = Set(AppFavoriteModel.stableKeys(for: rooms))
        let cancelled = state.favoriteRemovals.filter { keys.contains($0.identity.stableKey) }
        guard !pendingOnly || !cancelled.isEmpty else { return }
        let revisions = Set(cancelled.map(\.revision))
        let operations = state.operations.filter { revisions.contains($0.revision) }
        state.membershipRevision &+= 1
        state.favoriteRemovals.removeAll { revisions.contains($0.revision) }
        state.operations.removeAll { revisions.contains($0.revision) }
        persist()
        do {
            try await flush()
        } catch {
            let current = Set(state.favoriteRemovals.map(\.identity.stableKey))
            let restore = cancelled.filter { !current.contains($0.identity.stableKey) }
            let restoredIDs = Set(restore.map(\.revision))
            state.favoriteRemovals.append(contentsOf: restore)
            state.operations.append(contentsOf: operations.filter { restoredIDs.contains($0.revision) })
            state.membershipRevision &+= 1
            throw error
        }
    }

    @discardableResult
    func enqueueCredentialUpload(pluginID: String, version: SyncSessionVersion) throws -> UUID {
        guard pluginSyncEnabled else { throw disabledError() }
        let revision = UUID()
        upsertOperation(.init(
            revision: revision,
            accountScope: verifiedAccountScope,
            domain: .credentialUpload,
            itemID: pluginID,
            operation: .credentialUpload(pluginID: pluginID, version: version),
            businessVersion: Self.sessionVersionString(version),
            attempt: 0,
            notBefore: now(),
            lastError: nil,
            paused: false
        ))
        persist()
        return revision
    }

    @discardableResult
    func enqueueCredentialDownload(pluginID: String, version: SyncSessionVersion) throws -> UUID {
        guard pluginSyncEnabled else { throw disabledError() }
        let revision = UUID()
        upsertOperation(.init(
            revision: revision,
            accountScope: verifiedAccountScope,
            domain: .credentialDownload,
            itemID: pluginID,
            operation: .credentialDownload(pluginID: pluginID, version: version),
            businessVersion: Self.sessionVersionString(version),
            attempt: 0,
            notBefore: now(),
            lastError: nil,
            paused: false
        ))
        persist()
        return revision
    }

    func runNowAndCollectFailures(revisions: [UUID]) async -> [SyncError] {
        guard hasActiveSync else { return [] }
        if verifiedAccountScope == nil { await resumePendingOperations() }
        let epoch = accountEpoch
        for revision in revisions {
            guard var snapshot = operation(revision: revision), canRun(snapshot.domain) else { continue }
            guard snapshot.accountScope != nil else {
                snapshot.lastError = Self.unboundAccountError()
                snapshot.paused = true
                replaceOperation(snapshot)
                persist()
                continue
            }
            let key = operationKey(snapshot)
            if let existing = runningTasks[key] {
                await existing.task.value
                if existing.revision == revision {
                    continue
                }
                guard let refreshed = operation(revision: revision) else { continue }
                snapshot = refreshed
            }
            let operationSnapshot = snapshot
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.execute(operationSnapshot, key: key, epoch: epoch)
            }
            runningTasks[key] = .init(revision: operationSnapshot.revision, epoch: epoch, task: task)
            await task.value
        }
        return revisions.compactMap { operation(revision: $0)?.lastError }
    }

    func enqueuePluginSources(revision: UInt64, digest: String) throws {
        guard pluginSyncEnabled else { return }
        let operationRevision = UUID()
        upsertOperation(.init(
            revision: operationRevision,
            accountScope: verifiedAccountScope,
            domain: .pluginSources,
            itemID: "source-list",
            operation: .pluginSources(revision: revision, digest: digest),
            businessVersion: "\(revision):\(digest)",
            attempt: 0,
            notBefore: now(),
            lastError: nil,
            paused: false
        ))
        persist()
        scheduleEligibleOperations(epoch: accountEpoch)
    }

    func isFavoriteRemovalPending(stableKey: String) -> Bool {
        state.favoriteRemovals.contains { $0.identity.stableKey == stableKey }
    }

    func favoriteMembershipRevision() -> UInt64 {
        state.membershipRevision
    }

    func favoriteMembershipIsCurrent(_ revision: UInt64) -> Bool {
        state.membershipRevision == revision
    }

    func pendingFavoriteZoneDeleteIntents() -> [(stableKey: String, revision: UUID)] {
        guard favoriteRetriesEnabled, let scope = verifiedAccountScope else { return [] }
        return state.favoriteRemovals
            .filter { !$0.zoneDeleteComplete && $0.accountScope == scope }
            .map { ($0.identity.stableKey, $0.revision) }
    }

    func pendingMetadataForTesting() -> [PersistentSyncRetryMetadata] {
        state.operations
    }

    func favoriteRemovalsForTesting() -> [FavoriteRemovalIntent] {
        state.favoriteRemovals
    }

    func markFavoriteZoneDeleteComplete(stableKey: String, revision: UUID) {
        guard let scope = verifiedAccountScope,
              let index = state.favoriteRemovals.firstIndex(where: {
                  $0.identity.stableKey == stableKey && $0.revision == revision && $0.accountScope == scope
              }) else {
            return
        }
        state.favoriteRemovals[index].zoneDeleteComplete = true
        finishFavoriteRemovalIfComplete(at: index)
        persist()
    }

    func favoriteRemovalIsCurrent(stableKey: String, revision: UUID) -> Bool {
        guard favoriteRetriesEnabled, let scope = verifiedAccountScope else { return false }
        return state.favoriteRemovals.contains {
            $0.identity.stableKey == stableKey && $0.revision == revision && $0.accountScope == scope
        }
    }

    private func shouldContinueLegacyDelete(identity: LegacyFavoriteIdentity, revision: UUID) -> Bool {
        guard !Task.isCancelled, canRun(.favoriteLegacyDelete), let scope = verifiedAccountScope else { return false }
        return state.favoriteRemovals.contains {
            $0.identity == identity && $0.revision == revision && $0.accountScope == scope
        }
    }

    private func upsertOperation(_ operation: PersistentSyncRetryMetadata) {
        state.operations.removeAll {
            $0.domain == operation.domain && $0.itemID == operation.itemID
        }
        state.operations.append(operation)
    }

    private func favoriteItemID(_ identity: LegacyFavoriteIdentity) -> String {
        "\(identity.namespace)|\(identity.stableKey)"
    }

    private func scheduleEligibleOperations(epoch: UUID) {
        guard hasActiveSync, let scope = verifiedAccountScope else { return }
        let eligible = state.operations.filter {
            $0.accountScope == scope && canRun($0.domain) && !$0.paused && $0.notBefore <= now()
                && $0.lastError?.isRetryable != false
        }
        for operation in eligible {
            let key = "\(operation.domain.rawValue)|\(operation.itemID)"
            guard runningTasks[key] == nil else { continue }
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.execute(operation, key: key, epoch: epoch)
            }
            runningTasks[key] = .init(revision: operation.revision, epoch: epoch, task: task)
        }
        scheduleNextWake()
    }

    private func execute(_ snapshot: PersistentSyncRetryMetadata, key: String, epoch: UUID) async {
        func canApplyResult() -> Bool {
            canRun(snapshot.domain) && epoch == accountEpoch && !Task.isCancelled
        }
        defer {
            if runningTasks[key]?.revision == snapshot.revision,
               runningTasks[key]?.epoch == epoch {
                runningTasks.removeValue(forKey: key)
            }
            scheduleEligibleOperations(epoch: accountEpoch)
        }
        do {
            try await flush()
            guard canRun(snapshot.domain), !Task.isCancelled, epoch == accountEpoch,
                  let scope = verifiedAccountScope,
                  operation(revision: snapshot.revision)?.accountScope == scope else { return }
            let result: PersistentSyncExecutionResult
            if case .favoriteLegacyDelete(let identity) = snapshot.operation {
                try await executor.deleteLegacyFavorite(identity: identity) { [weak self] in
                    await self?.shouldContinueLegacyDelete(identity: identity, revision: snapshot.revision) == true
                }
                result = .complete
            } else {
                result = try await executor.execute(snapshot.operation)
            }
            guard canApplyResult(), let current = operation(revision: snapshot.revision),
                  current.accountScope == verifiedAccountScope else { return }
            switch result {
            case .complete:
                state.operations.removeAll { $0.revision == snapshot.revision }
                if snapshot.domain == .favoriteLegacyDelete,
                   let index = state.favoriteRemovals.firstIndex(where: { $0.revision == snapshot.revision }) {
                    state.favoriteRemovals[index].legacyComplete = true
                    finishFavoriteRemovalIfComplete(at: index)
                }
            case .paused:
                if var current = operation(revision: snapshot.revision) {
                    current.paused = true
                    replaceOperation(current)
                }
            }
            persist()
            try await flush()
        } catch is CancellationError {
            return
        } catch {
            guard canApplyResult(), var current = operation(revision: snapshot.revision) else { return }
            let syncError = (error as? SyncError) ?? SyncError.from(error)
            current.attempt += 1
            current.lastError = Self.persistableError(syncError)
            if syncError.isRetryable {
                let exponential = min(pow(2, Double(current.attempt)), 3_600)
                current.notBefore = now().addingTimeInterval(max(exponential, syncError.serverRetryAfter ?? 0))
            }
            replaceOperation(current)
            persist()
            try? await flush()
        }
    }

    private func operation(revision: UUID) -> PersistentSyncRetryMetadata? {
        state.operations.first { $0.revision == revision }
    }

    private func replaceOperation(_ operation: PersistentSyncRetryMetadata) {
        guard let index = state.operations.firstIndex(where: { $0.revision == operation.revision }) else { return }
        state.operations[index] = operation
    }

    private func finishFavoriteRemovalIfComplete(at index: Int) {
        guard state.favoriteRemovals.indices.contains(index) else { return }
        let intent = state.favoriteRemovals[index]
        guard intent.legacyComplete, intent.zoneDeleteComplete else { return }
        state.favoriteRemovals.remove(at: index)
    }

    private func scheduleNextWake() {
        wakeTask?.cancel()
        guard hasActiveSync, let scope = verifiedAccountScope,
              let next = state.operations
                .filter({ operation in
                    operation.accountScope == scope && canRun(operation.domain) && !operation.paused
                        && operation.lastError?.isRetryable == true
                        && operation.notBefore > now()
                        && runningTasks[operationKey(operation)] == nil
                })
                .map(\.notBefore).min() else { return }
        let delay = max(0, next.timeIntervalSince(now()))
        wakeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.scheduleEligibleOperations(epoch: self.accountEpoch)
        }
    }

    private func invalidateAccountEpoch() {
        accountEpoch = UUID()
        verifiedAccountScope = nil
        resumeTask?.cancel()
        resumeTask = nil
        for running in runningTasks.values { running.task.cancel() }
        // execute's defer releases each key after cancellation, including across
        // a quick disable/enable where both epochs refer to the same account.
        wakeTask?.cancel()
        wakeTask = nil
        if hasActiveSync { requestResume() }
    }

    private func operationKey(_ operation: PersistentSyncRetryMetadata) -> String {
        "\(operation.domain.rawValue)|\(operation.itemID)"
    }

    private static func persistableError(_ error: SyncError) -> SyncError {
        SyncError(
            code: error.code,
            kind: error.kind,
            title: error.title,
            advice: error.advice,
            rawDescription: "persisted-sync-error",
            serverRetryAfter: error.serverRetryAfter
        )
    }

    private static func unboundAccountError() -> SyncError {
        SyncError(
            code: -302,
            kind: .notSignedIn,
            title: "同步操作未关联 iCloud 账户",
            advice: "请登录 iCloud 后手动重试。",
            rawDescription: "persisted-sync-error"
        )
    }

    /// 主 actor 按修改顺序串联写入。每一项都是完整快照，前一项失败也允许下一项恢复。
    private func persist() {
        guard initialRead == nil else {
            needsWriteAfterRead = true
            return
        }
        let previous = pendingWrite
        pendingWrite = Task { [disk, state] in
            _ = await previous?.result
            try await disk.save(state)
        }
    }

    /// 需要持久化保证的调用方（本地成员变更、远端执行、重新启动）在边界上等待。
    func flush() async throws {
        await prepare()
        try await pendingWrite?.value
    }

    private func disabledError() -> SyncError {
        SyncError(
            code: -301,
            kind: .configuration,
            title: "未启用插件同步重试",
            advice: nil,
            rawDescription: "PersistentSyncRetryCoordinator.pluginSyncEnabled=false"
        )
    }

    nonisolated static func pluginSourceDigest(_ sourceURLs: [String]) -> String {
        let joined = sourceURLs.joined(separator: "\u{1f}")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func accountRetryDelay(attempt: Int, error: SyncError) -> TimeInterval {
        max(min(pow(2, Double(max(1, attempt))), 300), error.serverRetryAfter ?? 0)
    }

    private static func sessionVersionString(_ version: SyncSessionVersion) -> String {
        let time = version.updatedAt?.timeIntervalSince1970.description ?? "nil"
        return "\(version.metadataRevision)|\(version.isPresent)|\(version.state?.rawValue ?? "nil")|\(time)"
    }
}
