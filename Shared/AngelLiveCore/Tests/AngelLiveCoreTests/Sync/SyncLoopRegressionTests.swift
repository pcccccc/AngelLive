import CloudKit
import Foundation
import os.lock
import Testing
@testable import AngelLiveCore

@Suite("Sync loop and legacy import regressions", .serialized)
@MainActor
struct SyncLoopRegressionTests {

    // MARK: - Item 1: HistoryModel encapsulation & legacy sync semantics

    @Test("HistoryModel.mergeHistories populates empty history, deduplicates by source+roomId, and enforces 100-item cap")
    func historyMergeAndReplaceSemantics() throws {
        let suite = "SyncLoopRegressionTests.history.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = HistoryModel(defaults: defaults)
        #expect(model.watchList.isEmpty)

        let sourceARoom1 = Self.room(id: "1001", source: "source-a")
        let sourceBRoom1 = Self.room(id: "1001", source: "source-b")
        let sourceARoom2 = Self.room(id: "1002", source: "source-a")

        // Previously broken when watchList was empty (contains(where: !=) was always false).
        model.mergeHistories([sourceARoom1, sourceBRoom1])
        #expect(model.watchList == [sourceARoom1, sourceBRoom1])
        #expect(HistoryModel(defaults: defaults).watchList == [sourceARoom1, sourceBRoom1])

        // Re-merging existing rooms plus a new room must not duplicate existing entries.
        model.mergeHistories([sourceARoom1, sourceARoom2, sourceBRoom1])
        #expect(model.watchList == [sourceARoom1, sourceBRoom1, sourceARoom2])
        #expect(HistoryModel(defaults: defaults).watchList == [sourceARoom1, sourceBRoom1, sourceARoom2])

        // Cap at 100 items on replace/merge.
        let overflow = (1...120).map { Self.room(id: "room-\($0)", source: "source-a") }
        model.replaceHistories(overflow)
        #expect(model.watchList.count == 100)
        #expect(model.watchList.first?.roomId == "room-1")
        #expect(model.watchList.last?.roomId == "room-100")
        #expect(HistoryModel(defaults: defaults).watchList.count == 100)
    }

    @Test("FavoriteSyncImportChanges.matches distinguishes same roomId from different sources")
    func legacyFavoriteMatchIncludesLiveType() {
        let roomA = Self.room(id: "shared-room", userId: "u-1", source: "source-a")
        let roomB = Self.room(id: "shared-room", userId: "u-1", source: "source-b")
        let sameSource = Self.room(id: "shared-room", userId: "u-2", source: "source-a")

        #expect(!FavoriteSyncImportChanges.matches(roomA, roomB))
        #expect(FavoriteSyncImportChanges.matches(roomA, sameSource))
    }

    // MARK: - Item 2: FavoriteSyncEngine CloudKit date precision & no-op writeback

    @Test("fullReconcilePlan ignores sub-millisecond CloudKit date rounding on pinned favorites")
    func fullReconcileIgnoresSubMillisecondPinRounding() {
        let exact = Date(timeIntervalSince1970: 1_750_000_000.123456)
        let roundedDown = Date(timeIntervalSince1970: 1_750_000_000.123000)
        let roundedUp = Date(timeIntervalSince1970: 1_750_000_000.123900)

        let local = Self.room(id: "pinned-1", source: "source-a", pin: exact, updated: exact)
        let remoteDown = Self.room(id: "pinned-1", source: "source-a", pin: roundedDown, updated: roundedDown)
        let remoteUp = Self.room(id: "pinned-1", source: "source-a", pin: roundedUp, updated: roundedUp)

        let planDown = FavoriteSyncEngine.fullReconcilePlan(
            local: [local], server: [remoteDown], isRemovalPending: { _ in false }
        )
        #expect(!planDown.changed)
        #expect(planDown.uploads.isEmpty)

        let planUp = FavoriteSyncEngine.fullReconcilePlan(
            local: [local], server: [remoteUp], isRemovalPending: { _ in false }
        )
        #expect(!planUp.changed)
        #expect(planUp.uploads.isEmpty)
    }

    @Test("fullReconcilePlan still uploads genuinely newer local pin and pulls genuinely newer remote pin")
    func fullReconcilePropagatesGenuinePinUpdates() {
        let older = Date(timeIntervalSince1970: 1_750_000_000)
        let newer = Date(timeIntervalSince1970: 1_750_000_010)

        let localNewer = Self.room(id: "room-a", source: "source-a", pin: newer, updated: newer)
        let remoteOlder = Self.room(id: "room-a", source: "source-a", pin: nil, updated: older)
        let uploadPlan = FavoriteSyncEngine.fullReconcilePlan(
            local: [localNewer], server: [remoteOlder], isRemovalPending: { _ in false }
        )
        #expect(!uploadPlan.changed)
        #expect(uploadPlan.uploads.map(\.roomId) == ["room-a"])

        let localOlder = Self.room(id: "room-b", source: "source-a", pin: nil, updated: older)
        let remoteNewer = Self.room(id: "room-b", source: "source-a", pin: newer, updated: newer)
        let pullPlan = FavoriteSyncEngine.fullReconcilePlan(
            local: [localOlder], server: [remoteNewer], isRemovalPending: { _ in false }
        )
        #expect(pullPlan.changed)
        #expect(pullPlan.uploads.isEmpty)
        #expect(pullPlan.merged.first?.pinnedAt == newer)
    }

    @Test("applyFetchedDetailed skips disk write and reports unchanged when CloudKit echoes identical rooms")
    func applyFetchedSkipsNoOpWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sync-noop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FavoriteLocalStore(directory: directory)
        let exact = Date(timeIntervalSince1970: 1_750_000_000.456789)
        let rounded = Date(timeIntervalSince1970: 1_750_000_000.456000)
        let local = Self.room(id: "room-1", source: "source-a", pin: exact, updated: exact)
        let echoed = Self.room(id: "room-1", source: "source-a", pin: rounded, updated: rounded)
        #expect(await store.save([local]))
        let before = await store.loadVersioned()

        let session = FavoriteSyncSession()
        let coordinator = PersistentSyncRetryCoordinator(
            executor: SyncLoopTestRetryExecutor(),
            stateURL: directory.appendingPathComponent("state.plist"),
            now: Date.init
        )
        var saveCalls = 0
        let result = await FavoriteSyncEngine.applyFetchedDetailed(
            modifications: [echoed],
            deletionKeys: [],
            session: session,
            localStore: store,
            coordinator: coordinator,
            pendingSaves: { [] },
            save: { rooms, revision in
                saveCalls += 1
                return await session.save(rooms, revision: revision, to: store)
            }
        )
        #expect(result == .applied(changed: false))
        #expect(saveCalls == 0)
        #expect(await store.loadVersioned().revision == before.revision)
    }

    @Test("AppFavoriteModel skips no-op membership snapshot reloads and respects automatic cloud sync cooldown")
    func favoriteModelNoOpReloadAndCloudCooldown() throws {
        let suite = "SyncLoopRegressionTests.fav.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fav-cooldown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        var clock = Date(timeIntervalSince1970: 1_750_000_000)
        let store = FavoriteLocalStore(directory: directory)
        let engine = FavoriteSyncEngine(localStore: store)
        let model = AppFavoriteModel(
            refreshNow: { clock },
            defaults: defaults,
            localStore: store,
            syncEngine: engine
        )

        let room = Self.room(id: "room-1", source: "source-a", pin: nil, updated: clock)
        model.applyMembershipSnapshot([room])
        let versionAfterInitial = model.listVersion
        model.applyMembershipSnapshot([room])
        #expect(model.listVersion == versionAfterInitial)

        // Cooldown applies to automatic cloud sync within 60s for the same engine generation.
        #expect(!model.shouldSkipAutomaticCloudMembershipSync())
        model.applyCloudState(isReady: true, message: "正常", now: clock)
        model.recordCloudMembershipSyncSuccess(engineGeneration: engine.generation, now: clock)
        #expect(model.shouldSkipAutomaticCloudMembershipSync())

        clock = clock.addingTimeInterval(30)
        #expect(model.shouldSkipAutomaticCloudMembershipSync())

        clock = clock.addingTimeInterval(31)
        #expect(!model.shouldSkipAutomaticCloudMembershipSync())

        // Disabling sync clears cooldown state.
        model.recordCloudMembershipSyncSuccess(engineGeneration: engine.generation, now: clock)
        #expect(model.shouldSkipAutomaticCloudMembershipSync())
        model.favoriteICloudSyncEnabled = false
        model.favoriteICloudSyncEnabled = true
        #expect(!model.shouldSkipAutomaticCloudMembershipSync())

        // Full reconcile runs on cold start, manual force, or after 30-minute interval.
        #expect(model.shouldRunFullReconcile(force: false, now: clock))
        model.recordFullReconcileSuccess(engineGeneration: engine.generation, now: clock)
        #expect(!model.shouldRunFullReconcile(force: false, now: clock))
        #expect(!model.shouldRunFullReconcile(force: false, now: clock.addingTimeInterval(1_799)))
        #expect(model.shouldRunFullReconcile(force: true, now: clock.addingTimeInterval(5)))
        #expect(model.shouldRunFullReconcile(force: false, now: clock.addingTimeInterval(1_800)))
    }

    @Test("Removing or adding a single favorite preserves refresh freshness of already-fresh rooms")
    func singleFavoriteMutationPreservesOtherRoomsCooldown() async throws {
        let suite = "SyncLoopRegressionTests.single.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fav-single-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let counts = OSAllocatedUnfairLock(initialState: [String: Int]())
        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, _, _ in
                counts.withLock { $0[room.roomId, default: 0] += 1 }
                var updated = room
                updated.liveState = "1"
                return updated
            },
            pluginResolver: FavoritePluginIDResolver { _ in "fixture.plugin" },
            failureCacheInvalidator: .none
        )
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let model = AppFavoriteModel(
            refreshSession: session,
            refreshNow: { now },
            defaults: defaults,
            localStore: FavoriteLocalStore(directory: directory)
        )
        let room1 = Self.room(id: "r1", source: "source-a")
        let room2 = Self.room(id: "r2", source: "source-a")
        let room3 = Self.room(id: "r3", source: "source-a")
        model.roomList = [room1, room2]

        await model.refreshStatesAndApply(members: model.roomList, trigger: .automatic)
        let firstDeadline = ContinuousClock.now + .seconds(15)
        while model.lastFavoriteRefreshSummary == nil, ContinuousClock.now < firstDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(counts.withLock { $0["r1"] } == 1)
        #expect(counts.withLock { $0["r2"] } == 1)

        // Removing one favorite keeps remaining room fresh (zero network calls).
        model.roomList = [room1]
        #expect(!model.shouldSync())
        await model.refreshStatesAndApply(members: model.roomList, trigger: .automatic)
        #expect(counts.withLock { $0["r1"] } == 1)

        // Adding one new favorite refreshes ONLY the new room, not the already-fresh room.
        model.roomList = [room1, room3]
        #expect(model.shouldSync())
        await model.refreshStatesAndApply(members: model.roomList, trigger: .automatic)
        let secondDeadline = ContinuousClock.now + .seconds(15)
        while counts.withLock({ $0["r3"] }) != 1, ContinuousClock.now < secondDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(counts.withLock { $0["r1"] } == 1)
        #expect(counts.withLock { $0["r3"] } == 1)
    }

    @Test("PlatformAPICredentialRefreshGate preserves 1-hour cooldown across foreground transitions")
    func apiCredentialRefreshGateEnforcesCooldown() {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_750_000_000))
        let gate = PlatformAPICredentialRefreshGate(interval: 3_600, now: { clock.now })
        #expect(gate.remainingCooldown() == 0)

        gate.recordValidated()
        #expect(gate.remainingCooldown() == 3_600)

        clock.advance(by: 15)
        #expect(gate.remainingCooldown() == 3_585)

        clock.advance(by: 3_585)
        #expect(gate.remainingCooldown() == 0)

        gate.recordValidated()
        gate.reset()
        #expect(gate.remainingCooldown() == 0)
    }

    // MARK: - Item 2: PlaylistSyncService launch double-sync & empty save

    @Test("PlaylistSyncService coalesces foreground active notification during launch and skips empty cloud write",
          .timeLimit(.minutes(1)))
    func playlistSyncCoalescesForegroundAndSkipsEmptyWrite() async {
        let store = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        let cloud = CountingPlaylistCloud()
        let center = NotificationCenter()
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_750_000_000))
        var readings = clock.samples.stream.makeAsyncIterator()

        let service = PlaylistSyncService(
            store: store,
            cloud: cloud,
            isEnabled: { true },
            notificationCenter: center,
            now: clock.sample,
            foregroundCooldown: 30
        )

        let gate = AsyncTestGate()
        await cloud.holdNextFetch(gate)
        await service.start()
        await gate.waitUntilEntered()

        // iOS posts UIApplicationDidBecomeActiveNotification right after launch while start's sync is in flight.
        center.post(name: Notification.Name("UIApplicationDidBecomeActiveNotification"), object: nil)
        await gate.release()
        // A successful sync records its completion before the next foreground cooldown check.
        #expect(await readings.next() == clock.now)

        #expect(await cloud.fetches == 1)
        #expect(await cloud.saves == 0)

        // Another foreground activation within cooldown should not hit CloudKit again.
        center.post(name: Notification.Name("UIApplicationDidBecomeActiveNotification"), object: nil)
        #expect(await readings.next() == clock.now)
        #expect(await cloud.fetches == 1)

        // After cooldown elapses, foreground activation fetches once.
        clock.advance(by: 31)
        let secondGate = AsyncTestGate()
        await cloud.holdNextFetch(secondGate)
        center.post(name: Notification.Name("UIApplicationDidBecomeActiveNotification"), object: nil)
        await secondGate.waitUntilEntered()
        await secondGate.release()
        #expect(await cloud.fetches == 2)
    }

    // MARK: - Item 2: PlatformAppearanceSyncService foreground coalescing

    @Test("PlatformAppearanceSyncService coalesces foreground active notification during launch and within cooldown",
          .timeLimit(.minutes(1)))
    func appearanceSyncCoalescesForeground() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("appearance-fg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        let assets = PlatformAppearanceAssetCache(directory: directory.appendingPathComponent("assets"))
        let cloud = CountingAppearanceCloud()
        let center = NotificationCenter()
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_750_000_000))
        var readings = clock.samples.stream.makeAsyncIterator()

        let service = PlatformAppearanceSyncService(
            store: store,
            assets: assets,
            cloud: cloud,
            syncAvailable: false,
            isEnabled: { true },
            notificationCenter: center,
            now: clock.sample,
            foregroundCooldown: 30
        )

        let gate = AsyncTestGate()
        await cloud.holdNextFetch(gate)
        await service.start()
        let enableTask = Task { await service.setSyncAvailable(true) }
        await gate.waitUntilEntered()

        center.post(name: Notification.Name("UIApplicationDidBecomeActiveNotification"), object: nil)
        await gate.release()
        await enableTask.value
        #expect(await readings.next() == clock.now)

        #expect(await cloud.fetches == 1)

        // Immediate foreground return within cooldown does not re-fetch.
        center.post(name: Notification.Name("UIApplicationDidBecomeActiveNotification"), object: nil)
        #expect(await readings.next() == clock.now)
        #expect(await cloud.fetches == 1)

        // Explicit manual sync still runs immediately.
        #expect(await service.sync() == .synced)
        #expect(await cloud.fetches == 2)
    }

    // MARK: - Item 2: StreamBookmarkService no-op publish suppression

    @Test("StreamBookmarkService.syncFromCloud does not post change notification when cloud snapshot is unchanged")
    func streamBookmarkNoOpSyncSkipsPublish() async throws {
        let suite = "SyncLoopRegressionTests.bookmarks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let cloud = MinimalBookmarkCloud()
        let bookmark = StreamBookmark(
            id: "bm-1",
            title: "Stream A",
            url: "https://stream.example.invalid/live.m3u8",
            addedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
        cloud.seed(bookmark)
        let service = StreamBookmarkService(defaults: defaults, cloud: cloud)

        // First sync pulls the bookmark and publishes once.
        let notifications = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(
            forName: .directStreamsDidChange, object: service, queue: nil
        ) { _ in notifications.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }

        await service.syncFromCloud()
        let revAfterFirst = service.versionedSnapshot().revision
        #expect(notifications.withLock { $0 } == 1)
        #expect(service.currentBookmarksSnapshot() == [bookmark])

        // Second sync with identical cloud data must NOT bump revision or post notification.
        await service.syncFromCloud()
        #expect(service.versionedSnapshot().revision == revAfterFirst)
        #expect(notifications.withLock { $0 } == 1)
    }

    @Test("StreamBookmarkService.syncFromCloudIfNeeded enforces foreground cooldown and flags lastPlayedAt-only updates")
    func streamBookmarkCooldownAndCatalogFlag() async throws {
        let suite = "SyncLoopRegressionTests.bookmarks.cooldown.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_750_000_000))
        let cloud = MinimalBookmarkCloud()
        let bookmark = StreamBookmark(
            id: "bm-1",
            title: "Stream A",
            url: "https://stream.example.invalid/live.m3u8",
            addedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
        cloud.seed(bookmark)
        let service = StreamBookmarkService(defaults: defaults, cloud: cloud, now: { clock.now })

        await service.syncFromCloudIfNeeded(minInterval: 60)
        #expect(cloud.pageCalls == 1)

        // Within cooldown: does not query CloudKit again.
        clock.advance(by: 20)
        await service.syncFromCloudIfNeeded(minInterval: 60)
        #expect(cloud.pageCalls == 1)

        // Past cooldown: queries CloudKit again.
        clock.advance(by: 41)
        await service.syncFromCloudIfNeeded(minInterval: 60)
        #expect(cloud.pageCalls == 2)

        // updateLastPlayed posts notification with catalogChanged == false.
        let catalogFlags = OSAllocatedUnfairLock(initialState: [Bool]())
        let token = NotificationCenter.default.addObserver(
            forName: .directStreamsDidChange, object: service, queue: nil
        ) { note in
            let changed = (note.userInfo?[Notification.Name.directStreamCatalogChangedKey] as? Bool) ?? true
            catalogFlags.withLock { $0.append(changed) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        await service.updateLastPlayed(bookmark)
        #expect(catalogFlags.withLock { $0 } == [false])
    }

    // MARK: - Helpers

    private static func room(
        id: String,
        userId: String? = nil,
        source: String,
        pin: Date? = nil,
        updated: Date? = nil
    ) -> LiveModel {
        LiveModel(
            userName: "Fixture \(id)",
            roomTitle: "Room \(id)",
            roomCover: "",
            userHeadImg: "",
            liveType: LiveType(rawValue: source)!,
            liveState: "1",
            userId: userId ?? "user-\(id)",
            roomId: id,
            liveWatchedCount: nil,
            identityUpdatedAt: updated,
            pinnedAt: pin
        )
    }
}

private final class MutableTestClock: Sendable {
    private let state: OSAllocatedUnfairLock<Date>
    let samples = AsyncStream.makeStream(of: Date.self)
    init(_ initial: Date) { state = OSAllocatedUnfairLock(initialState: initial) }
    var now: Date { state.withLock { $0 } }
    func sample() -> Date {
        let value = now
        samples.continuation.yield(value)
        return value
    }
    func advance(by seconds: TimeInterval) { state.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private actor SyncLoopTestRetryExecutor: PersistentSyncRetryExecuting {
    func currentAccountScope() async throws -> String { "account-a" }
    func deleteLegacyFavorite(identity: LegacyFavoriteIdentity, shouldContinue: @escaping @Sendable () async -> Bool) async throws {}
    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult { .paused }
}

private actor CountingPlaylistCloud: PlaylistCloudStoring {
    var fetches = 0
    var saves = 0
    private var gate: AsyncTestGate?

    func holdNextFetch(_ gate: AsyncTestGate) { self.gate = gate }

    func fetch() async throws -> PlaylistCloudPayload {
        fetches += 1
        if let gate {
            self.gate = nil
            await gate.wait()
        }
        return PlaylistCloudPayload(snapshot: .empty, version: nil)
    }

    func save(_ snapshot: PlaylistInstanceSnapshot, over version: CKRecord?) async throws -> PlaylistCloudWriteResult {
        saves += 1
        return .saved
    }
}

private actor CountingAppearanceCloud: PlatformAppearanceCloudStoring {
    var fetches = 0
    private var gate: AsyncTestGate?
    private let scope = PlatformAppearanceAssetCache.digest(for: Data("fixture.account".utf8))

    func holdNextFetch(_ gate: AsyncTestGate) { self.gate = gate }
    func accountScope() async throws -> String { scope }

    func fetch() async throws -> PlatformAppearanceCloudPayload {
        fetches += 1
        if let gate {
            self.gate = nil
            await gate.wait()
        }
        return PlatformAppearanceCloudPayload(snapshot: PlatformAppearanceSnapshot(), systemFields: nil)
    }

    func save(_ snapshot: PlatformAppearanceSnapshot, over systemFields: Data?) async throws -> PlatformAppearanceCloudWriteResult {
        .saved
    }

    func fetchAsset(_ id: String) async throws -> Data? { nil }
    func saveAssetIfNeeded(_ data: Data, id: String) async throws {}
}

@MainActor
private final class MinimalBookmarkCloud: StreamBookmarkCloud {
    typealias Cursor = Int
    private var records: [String: CKRecord] = [:]
    private(set) var pageCalls = 0

    func seed(_ bookmark: StreamBookmark) {
        let name = "stream_\(bookmark.id)"
        let record = CKRecord(recordType: "stream_bookmarks", recordID: CKRecord.ID(recordName: name))
        record["bookmark_id"] = bookmark.id as NSString
        record["title"] = bookmark.title as NSString
        record["url"] = bookmark.url as NSString
        record["added_at"] = bookmark.addedAt as NSDate
        record["last_played_at"] = bookmark.lastPlayedAt as NSDate?
        records[name] = record
    }

    func accountScope() async throws -> String { "account-a" }

    func page(owner: String, bookmarkID: String?, cursor: Int?) async throws -> StreamBookmarkPage<Int> {
        pageCalls += 1
        let list = records.values.filter { bookmarkID == nil || $0["bookmark_id"] as? String == bookmarkID }
        return (list.map { ($0.recordID, .success($0)) }, nil)
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord? { records[id.recordName] }
    func save(_ record: CKRecord) async throws { records[record.recordID.recordName] = record }
    func delete(_ id: CKRecord.ID) async throws { records.removeValue(forKey: id.recordName) }
}
