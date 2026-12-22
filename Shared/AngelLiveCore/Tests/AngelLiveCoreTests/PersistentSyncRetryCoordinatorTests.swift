import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Persistent sync retry coordinator", .serialized)
@MainActor
struct PersistentSyncRetryCoordinatorTests {
    @Test("Disabled plugin sync does not enqueue source retries")
    func disabledPluginSyncDoesNotEnqueueSources() throws {
        let fixture = try Fixture()
        try fixture.coordinator.enqueuePluginSources(revision: 1, digest: "digest")
        #expect(fixture.coordinator.pendingMetadataForTesting().isEmpty)
    }

    @Test("Favorite sync survives plugin removal and cannot restart persisted plugin operations")
    func favoriteOnlyReplay() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.stateURL.deletingLastPathComponent()) }
        let coordinator = fixture.coordinator
        coordinator.setPluginSyncEnabled(true)
        coordinator.startFavoriteSyncIfNeeded()
        await coordinator.resumePendingOperations()
        let credential = try coordinator.enqueueCredentialUpload(
            pluginID: "fixture.plugin",
            version: .init(metadataRevision: "revision", updatedAt: nil, state: nil, isPresent: false)
        )
        try coordinator.enqueuePluginSources(revision: 1, digest: "fixture")
        coordinator.setPluginSyncEnabled(false)
        let room = Self.room(namespace: DirectStreamPlatformIdentity.rawValue, roomID: "stream-a")
        let revision = try await coordinator.recordFavoriteRemoval(room)
        #expect(coordinator.pendingFavoriteZoneDeleteIntents().first?.revision == revision)
        #expect(revision != nil)
        try await coordinator.flush()

        let executor = MockPersistentSyncExecutor(mode: .scope("account-a"), execution: .complete)
        let restored = PersistentSyncRetryCoordinator(executor: executor, stateURL: fixture.stateURL, now: Date.init)
        restored.startFavoriteSyncIfNeeded()
        await restored.resumePendingOperations()
        let pluginWork = restored.pendingMetadataForTesting().filter { $0.domain != .favoriteLegacyDelete }
        #expect(pluginWork.count == 2)
        #expect(pluginWork.contains { $0.revision == credential })
        _ = await restored.runNowAndCollectFailures(revisions: pluginWork.map(\.revision))
        #expect(await executor.executionCount() == 0)
        #expect(restored.pendingFavoriteZoneDeleteIntents().first?.revision == revision)
        try await restored.flush()
    }

    @Test("Persisted metadata contains no credential or source values")
    func metadataContainsNoSecrets() async throws {
        let fixture = try Fixture(mode: .scope("account-a"), execution: .paused)
        fixture.coordinator.setPluginSyncEnabled(true)
        await fixture.coordinator.resumePendingOperations()
        try fixture.coordinator.enqueuePluginSources(
            revision: 4,
            digest: PersistentSyncRetryCoordinator.pluginSourceDigest([
                "https://source-a.example.invalid/private-index.json"
            ])
        )
        _ = try fixture.coordinator.enqueueCredentialUpload(
            pluginID: "fixture.plugin",
            version: .init(
                metadataRevision: "metadata-revision",
                updatedAt: Date(timeIntervalSince1970: 20),
                state: .authenticated,
                isPresent: true
            )
        )

        try await fixture.coordinator.flush()
        let encoded = String(decoding: try Data(contentsOf: fixture.stateURL), as: UTF8.self)
        #expect(!encoded.contains("private-index"))
        #expect(!encoded.contains("cookie"))
        #expect(!encoded.contains("token"))
    }

    @Test("Server retryAfter controls the persisted retry deadline")
    func serverRetryAfterControlsDeadline() async throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let retry = CKError(
            .requestRateLimited,
            userInfo: [CKErrorRetryAfterKey: 45.0]
        )
        let fixture = try Fixture(
            mode: .scope("account-a"),
            execution: .failure(retry),
            now: now
        )
        fixture.coordinator.setPluginSyncEnabled(true)
        await fixture.coordinator.resumePendingOperations()
        let revision = try fixture.coordinator.enqueueCredentialUpload(
            pluginID: "fixture.plugin",
            version: .init(
                metadataRevision: "revision-a",
                updatedAt: nil,
                state: nil,
                isPresent: false
            )
        )

        let failures = await fixture.coordinator.runNowAndCollectFailures(revisions: [revision])
        let pending = try #require(fixture.coordinator.pendingMetadataForTesting().first)
        #expect(failures.first?.serverRetryAfter == 45)
        #expect(pending.notBefore == now.addingTimeInterval(45))
    }

    @Test("An unbound offline operation stays unbound after restart")
    func unboundOperationDoesNotAdoptFutureAccount() async throws {
        let stateURL = try Fixture.makeStateURL()
        let offline = MockPersistentSyncExecutor(mode: .unavailable, execution: .paused)
        let first = PersistentSyncRetryCoordinator(executor: offline, stateURL: stateURL, now: Date.init)
        first.setPluginSyncEnabled(true)
        await first.resumePendingOperations()
        try first.enqueuePluginSources(revision: 1, digest: "digest")
        #expect(first.pendingMetadataForTesting().first?.accountScope == nil)
        first.setPluginSyncEnabled(false)
        try await first.flush()

        let online = MockPersistentSyncExecutor(mode: .scope("account-b"), execution: .complete)
        let restored = PersistentSyncRetryCoordinator(executor: online, stateURL: stateURL, now: Date.init)
        restored.setPluginSyncEnabled(true)
        await restored.resumePendingOperations()
        #expect(restored.pendingMetadataForTesting().first?.accountScope == nil)
        #expect(await online.executionCount() == 0)
    }

    @Test("Mutations during the initial read retain unrelated pending operations and persist the newest revision")
    func changesDuringRestore() async throws {
        let fixture = try Fixture(mode: .unavailable)
        let first = fixture.coordinator
        first.setPluginSyncEnabled(true)
        try first.enqueuePluginSources(revision: 1, digest: "old")
        let credential = try first.enqueueCredentialUpload(
            pluginID: "fixture.plugin",
            version: .init(metadataRevision: "one", updatedAt: nil, state: nil, isPresent: false)
        )
        first.setPluginSyncEnabled(false)
        try await first.flush()

        let offline = MockPersistentSyncExecutor(mode: .unavailable, execution: .paused)
        let next = PersistentSyncRetryCoordinator(executor: offline, stateURL: fixture.stateURL, now: Date.init)
        next.setPluginSyncEnabled(true)
        try next.enqueuePluginSources(revision: 2, digest: "new")
        next.setPluginSyncEnabled(false)
        try await next.flush()
        let restored = PersistentSyncRetryCoordinator(executor: offline, stateURL: fixture.stateURL, now: Date.init)
        await restored.prepare()
        let pending = restored.pendingMetadataForTesting()
        #expect(pending.count == 2)
        #expect(pending.contains { $0.revision == credential })
        #expect(pending.contains { $0.operation == .pluginSources(revision: 2, digest: "new") })
        #expect(pending.allSatisfy { $0.accountScope == nil })
    }

    @Test("Favorite deletion needs both cloud paths and explicit re-add cancels it")
    func favoriteDualCompletionAndReAdd() async throws {
        let retry = CKError(.networkFailure)
        let fixture = try Fixture(
            mode: .scope("account-a"),
            execution: .paused,
            legacyFailure: retry
        )
        fixture.coordinator.setPluginSyncEnabled(true)
        await fixture.coordinator.resumePendingOperations()
        let room = Self.room(namespace: "source-a", roomID: "room-1")
        let recordedRevision = try await fixture.coordinator.recordFavoriteRemoval(room)
        let removalRevision = try #require(recordedRevision)
        fixture.coordinator.markFavoriteZoneDeleteComplete(
            stableKey: AppFavoriteModel.favoriteUniqueKey(for: room),
            revision: removalRevision
        )
        #expect(fixture.coordinator.favoriteRemovalsForTesting().count == 1)

        try await fixture.coordinator.recordFavoriteAddition(room)
        #expect(fixture.coordinator.favoriteRemovalsForTesting().isEmpty)
        #expect(fixture.coordinator.pendingMetadataForTesting().allSatisfy {
            $0.domain != .favoriteLegacyDelete
        })
    }

    @Test("A failed durable removal cannot reappear with a later successful retry write")
    func failedRemovalDoesNotReachNextSnapshot() async throws {
        let fixture = try Fixture(mode: .unavailable)
        let coordinator = fixture.coordinator
        coordinator.setPluginSyncEnabled(true)
        await coordinator.resumePendingOperations()
        let room = Self.room(namespace: "source-a", roomID: "room-a")
        // A directory in place of the file makes the atomic replacement fail deterministically.
        try FileManager.default.createDirectory(at: fixture.stateURL, withIntermediateDirectories: false)
        await #expect(throws: SyncError.self) { try await coordinator.recordFavoriteRemoval(room) }
        #expect(coordinator.favoriteRemovalsForTesting().isEmpty)
        #expect(coordinator.pendingMetadataForTesting().isEmpty)
        try FileManager.default.removeItem(at: fixture.stateURL)
        try coordinator.enqueuePluginSources(revision: 3, digest: "new")
        try await coordinator.flush()
        coordinator.setPluginSyncEnabled(false)
        let executor = MockPersistentSyncExecutor(mode: .unavailable, execution: .paused)
        let restored = PersistentSyncRetryCoordinator(executor: executor, stateURL: fixture.stateURL, now: Date.init)
        await restored.prepare()
        #expect(restored.favoriteRemovalsForTesting().isEmpty)
        #expect(restored.pendingMetadataForTesting().map(\.domain) == [.pluginSources])
    }

    @Test("Favorite identity keeps source namespace for equal room IDs")
    func favoriteIdentityNamespacesRoomID() {
        let first = LegacyFavoriteIdentity(room: Self.room(namespace: "source-a", roomID: "same"))
        let second = LegacyFavoriteIdentity(room: Self.room(namespace: "source-b", roomID: "same"))
        #expect(first.namespace != second.namespace)
        #expect(first.stableKey != second.stableKey)
    }

    @Test("Favorite delete replay is scoped to the verified account")
    func favoriteDeleteReplayUsesVerifiedAccount() async throws {
        let executor = MockPersistentSyncExecutor(mode: .scope("account-a"), execution: .paused)
        let coordinator = PersistentSyncRetryCoordinator(
            executor: executor,
            stateURL: try Fixture.makeStateURL(),
            now: Date.init
        )
        coordinator.setPluginSyncEnabled(true)
        await coordinator.resumePendingOperations()
        _ = try await coordinator.recordFavoriteRemoval(Self.room(namespace: "source-a", roomID: "room-1"))
        #expect(coordinator.pendingFavoriteZoneDeleteIntents().count == 1)

        coordinator.setPluginSyncEnabled(false)
        await executor.setScope(.scope("account-b"))
        coordinator.setPluginSyncEnabled(true)
        await coordinator.resumePendingOperations()
        #expect(coordinator.pendingFavoriteZoneDeleteIntents().isEmpty)
    }

    @Test("A delayed delete receipt cannot complete a newer removal")
    func delayedDeleteReceiptDoesNotCompleteNewRemoval() async throws {
        let fixture = try Fixture(mode: .scope("account-a"), execution: .paused)
        fixture.coordinator.setPluginSyncEnabled(true)
        await fixture.coordinator.resumePendingOperations()
        let room = Self.room(namespace: "source-a", roomID: "room-1")
        let firstRecorded = try await fixture.coordinator.recordFavoriteRemoval(room)
        let first = try #require(firstRecorded)
        try await fixture.coordinator.recordFavoriteAddition(room)
        let secondRecorded = try await fixture.coordinator.recordFavoriteRemoval(room)
        let second = try #require(secondRecorded)

        fixture.coordinator.markFavoriteZoneDeleteComplete(
            stableKey: AppFavoriteModel.favoriteUniqueKey(for: room),
            revision: first
        )
        #expect(fixture.coordinator.favoriteRemovalIsCurrent(
            stableKey: AppFavoriteModel.favoriteUniqueKey(for: room),
            revision: second
        ))
        #expect(fixture.coordinator.favoriteRemovalsForTesting().first?.zoneDeleteComplete == false)
    }

    @Test("A paused operation only runs again after an explicit resume")
    func pausedOperationRequiresResume() async throws {
        let executor = MockPersistentSyncExecutor(mode: .scope("account-a"), execution: .paused)
        let coordinator = PersistentSyncRetryCoordinator(
            executor: executor,
            stateURL: try Fixture.makeStateURL(),
            now: { Date(timeIntervalSince1970: 1_000) }
        )
        coordinator.setPluginSyncEnabled(true)
        await coordinator.resumePendingOperations()
        let revision = try coordinator.enqueueCredentialUpload(
            pluginID: "fixture.plugin",
            version: .init(metadataRevision: "one", updatedAt: nil, state: nil, isPresent: false)
        )

        _ = await coordinator.runNowAndCollectFailures(revisions: [revision])
        #expect(await executor.executionCount() == 1)
        #expect(coordinator.pendingMetadataForTesting().first?.paused == true)

        await coordinator.resumePendingOperations()
        _ = await coordinator.runNowAndCollectFailures(revisions: [revision])
        #expect(await executor.executionCount() == 2)
    }

    @Test("Persisted failures discard raw external descriptions")
    func persistedFailureSanitizesRawDescription() async throws {
        let marker = "secret-marker-should-not-persist"
        let failure = NSError(domain: "fixture.error", code: 91, userInfo: [
            NSLocalizedDescriptionKey: marker
        ])
        let fixture = try Fixture(mode: .scope("account-a"), execution: .failure(failure))
        fixture.coordinator.setPluginSyncEnabled(true)
        await fixture.coordinator.resumePendingOperations()
        let revision = try fixture.coordinator.enqueueCredentialUpload(
            pluginID: "fixture.plugin",
            version: .init(metadataRevision: "one", updatedAt: nil, state: nil, isPresent: false)
        )

        _ = await fixture.coordinator.runNowAndCollectFailures(revisions: [revision])
        try await fixture.coordinator.flush()
        let encoded = String(decoding: try Data(contentsOf: fixture.stateURL), as: UTF8.self)
        #expect(!encoded.contains(marker))
        #expect(fixture.coordinator.pendingMetadataForTesting().first?.lastError?.rawDescription == "persisted-sync-error")
    }

    @Test("Account retry delay backs off and honors the server deadline")
    func accountRetryDelayPolicy() {
        let error = SyncError(
            code: 7,
            kind: .networkBlocked,
            title: "Unavailable",
            advice: nil,
            rawDescription: "fixture",
            serverRetryAfter: 45
        )
        #expect(PersistentSyncRetryCoordinator.accountRetryDelay(attempt: 1, error: error) == 45)
        #expect(PersistentSyncRetryCoordinator.accountRetryDelay(attempt: 9, error: error) == 300)
    }

    private static func room(namespace: String, roomID: String) -> LiveModel {
        LiveModel(
            userName: "Fixture",
            roomTitle: "Fixture",
            roomCover: "",
            userHeadImg: "",
            liveType: LiveType(rawValue: namespace)!,
            liveState: nil,
            userId: "user-1",
            roomId: roomID,
            liveWatchedCount: nil
        )
    }
}

private struct Fixture {
    let stateURL: URL
    let coordinator: PersistentSyncRetryCoordinator

    @MainActor
    init(
        mode: MockPersistentSyncExecutor.ScopeMode = .scope("account-a"),
        execution: MockPersistentSyncExecutor.Execution = .paused,
        legacyFailure: (any Error)? = nil,
        now: Date = Date(timeIntervalSince1970: 1_000)
    ) throws {
        stateURL = try Self.makeStateURL()
        coordinator = PersistentSyncRetryCoordinator(
            executor: MockPersistentSyncExecutor(
                mode: mode,
                execution: execution,
                legacyFailure: legacyFailure
            ),
            stateURL: stateURL,
            now: { now }
        )
    }

    static func makeStateURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("persistent-sync-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("state.plist")
    }
}

private actor MockPersistentSyncExecutor: PersistentSyncRetryExecuting {
    enum ScopeMode: Sendable {
        case scope(String)
        case unavailable
    }

    enum Execution: @unchecked Sendable {
        case complete
        case paused
        case failure(any Error)
    }

    private var mode: ScopeMode
    let execution: Execution
    let legacyFailure: (any Error)?
    private var executions = 0

    init(mode: ScopeMode, execution: Execution, legacyFailure: (any Error)? = nil) {
        self.mode = mode
        self.execution = execution
        self.legacyFailure = legacyFailure
    }

    func currentAccountScope() async throws -> String {
        switch mode {
        case .scope(let scope): return scope
        case .unavailable: throw CKError(.notAuthenticated)
        }
    }

    func deleteLegacyFavorite(
        identity: LegacyFavoriteIdentity,
        shouldContinue: @escaping @Sendable () async -> Bool
    ) async throws {
        _ = identity
        guard await shouldContinue() else { throw CancellationError() }
        if let legacyFailure { throw legacyFailure }
    }

    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult {
        _ = operation
        executions += 1
        switch execution {
        case .complete: return .complete
        case .paused: return .paused
        case .failure(let error): throw error
        }
    }

    func executionCount() -> Int { executions }

    func setScope(_ mode: ScopeMode) { self.mode = mode }
}
