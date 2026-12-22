import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Favorite synchronization races", .serialized)
@MainActor
struct FavoriteSyncRaceTests {
    @Test("Direct favorites use local storage and can cancel pending deletes with no installed plugins")
    func directFavoritesWithoutPlugins() async throws {
        let fixture = try FavoriteRetryFixture()
        defer { fixture.cleanUp() }
        let executor = FavoriteRetryProbe()
        let coordinator = fixture.coordinator(executor: executor)
        coordinator.startFavoriteSyncIfNeeded()
        await coordinator.resumePendingOperations()
        #expect(!coordinator.isPluginSyncEnabled)
        try coordinator.enqueuePluginSources(revision: 1, digest: "fixture")
        #expect(throws: SyncError.self) {
            try coordinator.enqueueCredentialUpload(
                pluginID: "fixture.plugin",
                version: .init(metadataRevision: "revision", updatedAt: nil, state: nil, isPresent: false)
            )
        }
        #expect(coordinator.pendingMetadataForTesting().isEmpty)
        let url = "https://stream.example.invalid/live?token=fixture-secret"
        let room = LiveModel.directStream(from: StreamBookmark(title: url, url: url))
        #expect(!AppFavoriteModel.consoleRequestBody(for: room).contains("fixture-secret"))
        #expect(!AppFavoriteModel.consoleSuccessSummary(verb: "Add", room: room, totalCount: 1).contains("fixture-secret"))
        let resolved = await FavoritePluginIDResolver.catalog.resolve([room])
        #expect(resolved.first?.pluginId == DirectStreamPlatformIdentity.rawValue)
        let recorded = try await coordinator.recordFavoriteRemoval(room)
        let revision = try #require(recorded)
        #expect(await coordinator.runNowAndCollectFailures(revisions: [revision]).isEmpty)
        #expect(executor.writePermissions == [true])
        #expect(executor.executed.isEmpty)
        #expect(coordinator.pendingFavoriteZoneDeleteIntents().first?.revision == revision)
        let model = fixture.model(coordinator: coordinator)
        model.favoriteICloudSyncEnabled = false
        try await model.addFavorite(room: room)
        #expect(coordinator.favoriteRemovalsForTesting().isEmpty)
        #expect(model.isFavorited(room: room))
        try await model.removeFavoriteRoom(room: room)
        #expect(!model.isFavorited(room: room))
        #expect(!coordinator.isPluginSyncEnabled)
        try await coordinator.flush()
    }

    @Test("An old delete receipt cannot clear a newer revision")
    func oldDeleteReceiptDoesNotAcknowledgeNewRevision() {
        let session = FavoriteSyncSession()
        let old = UUID()
        let current = UUID()
        session.queueDelete(key: "source-a:room-1", revision: old)
        session.beginSendingDeletes(keys: ["source-a:room-1"])
        session.queueDelete(key: "source-a:room-1", revision: current)
        #expect(session.acknowledgeDelete(key: "source-a:room-1") == nil)
        session.beginSendingDeletes(keys: ["source-a:room-1"])
        #expect(session.acknowledgeDelete(key: "source-a:room-1") == current)
    }

    @Test("Offline legacy deletion survives a disabled restart and resumes for the same revision")
    func offlineDeleteWaitsForFavoritePreferenceAfterRestart() async throws {
        let fixture = try FavoriteRetryFixture()
        defer { fixture.cleanUp() }
        let offline = FavoriteRetryProbe()
        offline.offline = true
        let first = fixture.coordinator(executor: offline)
        first.setPluginSyncEnabled(true)
        await first.resumePendingOperations()
        let recorded = try await first.recordFavoriteRemoval(Self.room("offline"))
        let revision = try #require(recorded)
        let failures = await first.runNowAndCollectFailures(revisions: [revision])
        #expect(failures.count == 1)
        let pending = try #require(first.pendingMetadataForTesting().first)
        #expect(pending.revision == revision)
        #expect(pending.attempt == 1)
        let intents = first.favoriteRemovalsForTesting()
        fixture.model(coordinator: first).favoriteICloudSyncEnabled = false
        first.setPluginSyncEnabled(false)

        let online = FavoriteRetryProbe()
        let restored = fixture.coordinator(executor: online, now: pending.notBefore)
        defer { restored.setPluginSyncEnabled(false) }
        restored.setPluginSyncEnabled(true)
        await restored.resumePendingOperations()
        try restored.enqueuePluginSources(revision: 1, digest: "fixture-digest")
        let other = try #require(restored.pendingMetadataForTesting().first { $0.domain == .pluginSources })
        _ = await restored.runNowAndCollectFailures(revisions: [revision, other.revision])
        #expect(online.writePermissions.isEmpty)
        #expect(online.executed == [other.operation])
        #expect(restored.pendingMetadataForTesting() == [pending])
        #expect(restored.favoriteRemovalsForTesting() == intents)
        #expect(restored.pendingFavoriteZoneDeleteIntents().isEmpty)

        let model = fixture.model(coordinator: restored)
        #expect(!model.favoriteICloudSyncEnabled)
        model.favoriteICloudSyncEnabled = true
        _ = await restored.runNowAndCollectFailures(revisions: [revision])
        #expect(online.writePermissions == [true])
        #expect(restored.pendingMetadataForTesting().isEmpty)
        let remaining = try #require(restored.favoriteRemovalsForTesting().first)
        #expect(remaining.revision == revision)
        #expect(remaining.legacyComplete && !remaining.zoneDeleteComplete)
    }

    @Test("Disabling during a legacy query fences its next write and late receipt", arguments: [false, true])
    func staleLegacyAttemptCannotFinishAfterToggle(reopenBeforeReceipt: Bool) async throws {
        let fixture = try FavoriteRetryFixture()
        defer { fixture.cleanUp() }
        let executor = FavoriteRetryProbe()
        let coordinator = fixture.coordinator(executor: executor)
        defer { coordinator.setPluginSyncEnabled(false) }
        let model = fixture.model(coordinator: coordinator)
        coordinator.setPluginSyncEnabled(true)
        await coordinator.resumePendingOperations()
        // A resume already in flight can start the delete while recordFavoriteRemoval
        // awaits its disk write. Hold that first query until both snapshots are captured.
        let (ready, signal) = AsyncStream<Void>.makeStream()
        defer { signal.finish() }
        executor.beforeFirstWrite = {
            var iterator = ready.makeAsyncIterator()
            _ = await iterator.next()
            model.favoriteICloudSyncEnabled = false
            if reopenBeforeReceipt { model.favoriteICloudSyncEnabled = true }
        }
        let recorded = try await coordinator.recordFavoriteRemoval(Self.room("pending"))
        let revision = try #require(recorded)
        let pending = coordinator.pendingMetadataForTesting()
        let intents = coordinator.favoriteRemovalsForTesting()
        signal.yield(())
        _ = await coordinator.runNowAndCollectFailures(revisions: [revision])
        if !reopenBeforeReceipt {
            #expect(executor.writePermissions == [false])
            #expect(coordinator.pendingMetadataForTesting() == pending)
            #expect(coordinator.favoriteRemovalsForTesting() == intents)
            model.favoriteICloudSyncEnabled = true
        }
        _ = await coordinator.runNowAndCollectFailures(revisions: [revision])
        #expect(executor.writePermissions == [false, true])
        #expect(coordinator.pendingMetadataForTesting().isEmpty)
        #expect(coordinator.favoriteRemovalsForTesting().first?.legacyComplete == true)
    }

    @Test("Stopping during atomic replacement preserves the last committed snapshot", arguments: [true, false])
    func stopDuringReplacement(hasPrevious: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let old = Data("committed".utf8)
        if hasPrevious { try old.write(to: url, options: .atomic) }
        let session = FavoriteSyncSession()
        let engine = FavoriteSyncEngine(session: session)
        let saved = try session.commit(to: url) {
            try Data("stale".utf8).write(to: url, options: .atomic)
            engine.stop()
        }
        #expect(!saved)
        if hasPrevious {
            #expect(try Data(contentsOf: url) == old)
        } else {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("An invalidated session cannot save before or after restart")
    func stoppedSessionCannotSave() async throws {
        let directory = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FavoriteLocalStore(directory: directory)
        let old = FavoriteSyncSession()
        let engine = FavoriteSyncEngine(localStore: store, session: old)
        let suiteName = "FavoriteSyncHardeningTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = AppFavoriteModel(defaults: defaults, localStore: store, syncEngine: engine)
        let initial = await store.loadVersioned()
        let initialGeneration = engine.generation
        #expect(model.favoriteICloudSyncEnabled)
        model.favoriteICloudSyncEnabled = false
        #expect(engine.generation != initialGeneration)
        #expect(await old.save([Self.room("old")], revision: initial.revision, to: store) == false)
        model.favoriteICloudSyncEnabled = true
        #expect(model.favoriteICloudSyncEnabled)
        #expect(await store.save([Self.room("new")]))
        let current = await store.loadVersioned()
        #expect(await old.save([Self.room("old")], revision: current.revision, to: store) == false)
        #expect(await store.load().map(\.roomId) == ["new"])
    }

    @Test("CAS conflict replays deletion against newer local favorites and pending saves")
    func casConflictReplaysRemoteDeletion() async throws {
        let directory = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FavoriteLocalStore(directory: directory)
        let deleted = Self.room("deleted")
        let pending = Self.room("pending")
        let new = Self.room("new")
        #expect(await store.save([deleted, pending]))
        let session = FavoriteSyncSession()
        let coordinator = PersistentSyncRetryCoordinator(
            executor: RaceTestExecutor(), stateURL: directory.appendingPathComponent("state.plist"), now: Date.init
        )
        var attempts = 0
        let result = await FavoriteSyncEngine.applyFetched(
            modifications: [],
            deletionKeys: Set([deleted, pending].map { AppFavoriteModel.favoriteUniqueKey(for: $0) }),
            session: session, localStore: store, coordinator: coordinator,
            pendingSaves: { [AppFavoriteModel.favoriteUniqueKey(for: pending)] },
            save: { rooms, revision in
                attempts += 1
                if attempts == 1 { _ = await store.save([deleted, pending, new]) }
                return await session.save(rooms, revision: revision, to: store)
            }
        )
        #expect(result)
        #expect(attempts >= 2)
        #expect(Set(await store.load().map(\.roomId)) == Set(["pending", "new"]))
    }

    @Test("A local edit preserves remote membership changes that arrived before it")
    func localEditAfterRemoteMembershipChange() async throws {
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel()
        let old = Self.room("old")
        let added = Self.room("added")
        let remote = Self.room("remote")
        #expect(await fixture.store.save([old]))
        model.roomList = [old]

        let session = FavoriteSyncSession()
        let beforeDeletion = await fixture.store.loadVersioned()
        #expect(await session.save([], revision: beforeDeletion.revision, to: fixture.store))
        #expect(model.roomList.map(\.roomId) == ["old"])
        try await model.addFavorite(room: added)
        #expect(await fixture.store.load().map(\.roomId) == ["added"])

        let beforeRemoteAddition = await fixture.store.loadVersioned()
        #expect(await session.save([added, remote], revision: beforeRemoteAddition.revision, to: fixture.store))
        try await model.removeFavoriteRoom(room: added)
        #expect(await fixture.store.load().map(\.roomId) == ["remote"])
    }

    @Test("Import deduplicates identities and commits membership, retry metadata and groups once")
    func importUsesOnePersistencePass() async throws {
        let fixture = try FavoriteRetryFixture()
        defer { fixture.cleanUp() }
        let coordinator = fixture.coordinator(executor: FavoriteRetryProbe())
        coordinator.setPluginSyncEnabled(true)
        defer { coordinator.setPluginSyncEnabled(false) }
        await coordinator.resumePendingOperations()
        let store = FavoriteLocalStore(directory: fixture.directory)
        let model = AppFavoriteModel(defaults: fixture.defaults, localStore: store, retryCoordinator: coordinator)
        let additions = (0..<50).map { Self.room("room-\($0)") }
        let otherSource = LiveModel(userName: "Different", roomTitle: "", roomCover: "", userHeadImg: "",
                                    liveType: LiveType(rawValue: "source-b")!, liveState: nil,
                                    userId: additions[0].userId, roomId: additions[0].roomId, liveWatchedCount: nil)
        let alias = LiveModel(userName: "Alias", roomTitle: "", roomCover: "", userHeadImg: "",
                              liveType: additions[1].liveType, liveState: nil,
                              userId: additions[1].userId, roomId: "changed", liveWatchedCount: nil)
        let data = try FavoriteBackupService.export(rooms: additions + [additions[0], alias, otherSource],
                                                    format: .angelLive, deviceName: nil)
        let version = model.listVersion
        let membership = coordinator.favoriteMembershipRevision()
        let initial = await store.loadVersioned()
        let report = try await model.importBackup(data)
        let saved = await store.loadVersioned()
        #expect(report.added == additions + [otherSource])
        #expect(report.skipped == [additions[0], alias])
        #expect(report.failed.isEmpty)
        #expect(saved.revision == initial.revision + 1)
        #expect(saved.rooms.count == report.addedCount)
        #expect(coordinator.favoriteMembershipRevision() == membership + 1)
        #expect(model.listVersion == version + 1)
        #expect(model.groupedRoomList.flatMap(\.roomList).count == report.addedCount)
        #expect(model.favoriteKeys.count == report.addedCount)
        #expect(model.isFavorited(room: otherSource))
        let repeated = try await model.importBackup(data)
        #expect(repeated.added.isEmpty && repeated.skippedCount == additions.count + 3)
        #expect(await store.loadVersioned().revision == saved.revision)
        #expect(coordinator.favoriteMembershipRevision() == membership + 1)
        #expect(model.listVersion == version + 1)
    }

    private static func room(_ id: String) -> LiveModel {
        LiveModel(userName: id, roomTitle: "", roomCover: "", userHeadImg: "",
                  liveType: LiveType(rawValue: "source-a")!, liveState: nil,
                  userId: "user-\(id)", roomId: id, liveWatchedCount: nil)
    }
}

@MainActor
private struct FavoriteRetryFixture {
    let directory: URL
    let suiteName: String
    let defaults: UserDefaults

    init() throws {
        let name = "FavoriteRetryFixture.\(UUID().uuidString)"
        suiteName = name
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        defaults = try #require(UserDefaults(suiteName: name))
    }

    func coordinator(executor: FavoriteRetryProbe, now: Date = Date()) -> PersistentSyncRetryCoordinator {
        PersistentSyncRetryCoordinator(
            executor: executor, stateURL: directory.appendingPathComponent("state.plist"), now: { now },
            favoriteRetriesEnabled: AppFavoriteModel.storedFavoriteSyncEnabled(in: defaults)
        )
    }

    func model(coordinator: PersistentSyncRetryCoordinator) -> AppFavoriteModel {
        AppFavoriteModel(defaults: defaults, localStore: FavoriteLocalStore(directory: directory),
                         retryCoordinator: coordinator)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private final class FavoriteRetryProbe: PersistentSyncRetryExecuting {
    var beforeFirstWrite: (@MainActor () async -> Void)?
    var offline = false
    private(set) var writePermissions: [Bool] = []
    private(set) var executed: [PersistentSyncRetryMetadata.Operation] = []

    func currentAccountScope() async throws -> String { "account-a" }

    func deleteLegacyFavorite(
        identity: LegacyFavoriteIdentity, shouldContinue: @escaping @Sendable () async -> Bool
    ) async throws {
        let checkpoint = beforeFirstWrite
        beforeFirstWrite = nil
        await checkpoint?()
        let permitted = await shouldContinue()
        writePermissions.append(permitted)
        // A late successful reply may arrive even after cancellation.
        guard permitted else { return }
        if offline { throw CKError(.networkFailure) }
    }

    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult {
        executed.append(operation)
        return .complete
    }
}

private actor RaceTestExecutor: PersistentSyncRetryExecuting {
    func currentAccountScope() async throws -> String { "account-a" }
    func deleteLegacyFavorite(identity: LegacyFavoriteIdentity,
                              shouldContinue: @escaping @Sendable () async -> Bool) async throws {}
    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult {
        .paused
    }
}
