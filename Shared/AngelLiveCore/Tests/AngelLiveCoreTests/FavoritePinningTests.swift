import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Favorite pinning")
struct FavoritePinningTests {
    private static let older = Date(timeIntervalSince1970: 1_700_000_000)
    private static let newer = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Legacy JSON without pin metadata decodes as unpinned")
    func legacyJSON() throws {
        let encoded = try JSONEncoder().encode(Self.room(pin: Self.older, updated: Self.newer))
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "pinnedAt")
        let decoded = try JSONDecoder().decode(LiveModel.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.pinnedAt == nil)
        #expect(decoded.identityUpdatedAt == Self.newer)
    }

    @Test("Cloud record mapping supports legacy records, pins and clearing")
    func cloudRecordMapping() throws {
        let record = CKRecord(recordType: "favorite_streamers")
        let pinned = Self.room(pin: Self.older, updated: Self.newer)
        FavoriteService.write(pinned, to: record)
        #expect(record["pinned_at"] as? Date == Self.older)
        #expect(try #require(FavoriteService.liveModel(from: record)).pinnedAt == Self.older)

        FavoriteService.write(Self.room(pin: nil, updated: Self.newer), to: record)
        #expect(record["pinned_at"] == nil)
        #expect(try #require(FavoriteService.liveModel(from: record)).pinnedAt == nil)
    }

    @Test("Pin metadata does not change favorite identity or equality")
    func identityDoesNotChange() {
        let original = Self.room(pin: nil, updated: Self.older)
        let pinned = Self.room(pin: Self.newer, updated: Self.newer)
        #expect(original == pinned)
        #expect(Set([original, pinned]).count == 1)
        #expect(AppFavoriteModel.favoriteUniqueKey(for: original) == AppFavoriteModel.favoriteUniqueKey(for: pinned))
    }

    @Test("Refreshing room metadata preserves the locally owned pin")
    func refreshPreservesPin() {
        let original = Self.room(pin: Self.older, updated: Self.newer)
        let incoming = Self.room(pin: nil, updated: nil)
        let result = AppFavoriteModel.mergingRefreshIdentity(
            old: original, incoming: incoming, identityKey: .roomId, otherFavorites: []
        )
        #expect(result.pinnedAt == Self.older)
        #expect(result.identityUpdatedAt == Self.newer)
    }

    @Test("Deduplication preserves the newer pin operation in either input order", arguments: [false, true])
    func deduplicationUsesLatestOperation(newerFirst: Bool) throws {
        let pinned = Self.room(pin: Self.older, updated: Self.older)
        let unpinned = Self.room(pin: nil, updated: Self.newer)
        let result = AppFavoriteModel.deduplicated(newerFirst ? [unpinned, pinned] : [pinned, unpinned])
        let merged = try #require(result.first)
        #expect(result.count == 1)
        #expect(merged.pinnedAt == nil)
        #expect(merged.identityUpdatedAt == Self.newer)
    }

    @Test("Deduplication keeps a newer pin in either input order", arguments: [false, true])
    func deduplicationKeepsNewPin(newerFirst: Bool) throws {
        let old = Self.room(pin: nil, updated: Self.older)
        let pinned = Self.room(pin: Self.newer, updated: Self.newer)
        let result = AppFavoriteModel.deduplicated(newerFirst ? [pinned, old] : [old, pinned])
        #expect(result.count == 1)
        #expect(try #require(result.first).pinnedAt == Self.newer)
        #expect(try #require(result.first).identityUpdatedAt == Self.newer)
    }

    @Test("Display sorting prioritizes pinned live rooms by newest pin")
    func displaySort() {
        let plain = Self.room(id: "plain", pin: nil, updated: nil, liveState: "1")
        let oldPin = Self.room(id: "old", pin: Self.older, updated: Self.older, liveState: "1")
        let newPin = Self.room(id: "new", pin: Self.newer, updated: Self.newer, liveState: "1")
        let offline = Self.room(id: "offline", pin: Self.newer, updated: Self.newer, liveState: "0")
        let input = [plain, oldPin, offline, newPin]
        #expect(AppFavoriteModel.sortedForDisplay(input, prioritizePinnedLive: true).map(\.roomId) == ["new", "old", "plain", "offline"])
        #expect(AppFavoriteModel.sortedForDisplay(input, prioritizePinnedLive: false).map(\.roomId) == ["plain", "old", "new", "offline"])
    }

    @Test("Pin and unpin update the favorite and persist both operations")
    @MainActor
    func pinAndUnpin() async throws {
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel()
        let room = Self.room(pin: nil, updated: Self.older, liveState: "1")
        model.roomList = [room]
        #expect(await fixture.store.save([room]))
        #expect(!model.isPinned(room))
        await model.setFavoritePinned(true, for: room)
        #expect(model.isPinned(room))
        let pinned = try #require(await fixture.store.load().first)
        #expect(pinned.pinnedAt != nil)
        #expect((pinned.identityUpdatedAt ?? .distantPast) > Self.older)

        await model.setFavoritePinned(false, for: room)
        #expect(!model.isPinned(room))
        let unpinned = try #require(await fixture.store.load().first)
        #expect(unpinned.pinnedAt == nil)
        #expect((unpinned.identityUpdatedAt ?? .distantPast) >= (pinned.identityUpdatedAt ?? .distantFuture))
    }

    @Test("Pinning cannot restore a member already removed from storage")
    @MainActor
    func pinDoesNotRestoreDeletedMember() async throws {
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel()
        let room = Self.room(pin: nil, updated: Self.older, liveState: "1")
        model.roomList = [room]
        #expect(await fixture.store.save([]))
        await model.setFavoritePinned(true, for: room)
        #expect(!model.isPinned(room))
        #expect(model.roomList.first?.identityUpdatedAt == Self.older)
        #expect(await fixture.store.load().isEmpty)
    }

    @Test("Membership readback adopts newer identity and pin while retaining live data")
    func membershipReadback() throws {
        let current = Self.room(userID: "old-user", pin: nil, updated: Self.older, liveState: "1", watched: "42")
        let member = Self.room(userID: "new-user", pin: Self.newer, updated: Self.newer)
        let result = try #require(AppFavoriteModel.mergingMembership([member], preserving: [current]).first)
        #expect(result.userId == "new-user")
        #expect(result.pinnedAt == Self.newer)
        #expect(result.liveState == "1")
        #expect(result.liveWatchedCount == "42")
    }

    @Test("Cloud rekey preserves the newer local pin operation", arguments: [false, true])
    @MainActor
    func cloudRekey(localIsPinned: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-pin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FavoriteLocalStore(directory: directory)
        let local = Self.room(id: "old", userID: "shared-user", pin: localIsPinned ? Self.newer : nil, updated: Self.newer, liveState: "1", watched: "42")
        let remote = Self.room(id: "new", userID: "shared-user", pin: localIsPinned ? nil : Self.older, updated: Self.older)
        #expect(await store.save([local]))
        let session = FavoriteSyncSession()
        let coordinator = PersistentSyncRetryCoordinator(
            executor: PinningRetryExecutor(), stateURL: directory.appendingPathComponent("state.plist"), now: Date.init
        )
        let applied = await FavoriteSyncEngine.applyFetched(
            modifications: [remote], deletionKeys: [AppFavoriteModel.favoriteUniqueKey(for: local)],
            session: session, localStore: store, coordinator: coordinator, pendingSaves: { [] },
            save: { rooms, revision in await session.save(rooms, revision: revision, to: store) }
        )
        #expect(applied)
        let rooms = await store.load()
        let result = try #require(rooms.first)
        #expect(rooms.count == 1)
        #expect(result.roomId == "new")
        #expect(result.pinnedAt == local.pinnedAt)
        #expect(result.identityUpdatedAt == Self.newer)
        #expect(result.liveState == "1")
        #expect(result.liveWatchedCount == "42")
    }

    @Test("Local persistence round trips a pin and its subsequent removal")
    func localPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-pin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FavoriteLocalStore(directory: directory)
        #expect(await store.save([Self.room(pin: Self.older, updated: Self.older)]))
        let restored = FavoriteLocalStore(directory: directory)
        #expect(await restored.load().first?.pinnedAt == Self.older)
        #expect(await restored.save([Self.room(pin: nil, updated: Self.newer)]))
        let reopened = FavoriteLocalStore(directory: directory)
        let room = try #require(await reopened.load().first)
        #expect(room.pinnedAt == nil)
        #expect(room.identityUpdatedAt == Self.newer)
    }

    @Test("Cloud merge applies the newer pin operation and retains local live state", arguments: [false, true], [false, true])
    @MainActor
    func fetchedMerge(remoteIsNewer: Bool, remoteIsPinned: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("favorite-pin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FavoriteLocalStore(directory: directory)
        let local = Self.room(pin: remoteIsPinned ? nil : Self.older, updated: remoteIsNewer ? Self.older : Self.newer, liveState: "1")
        let remote = Self.room(pin: remoteIsPinned ? Self.older : nil, updated: remoteIsNewer ? Self.newer : Self.older)
        #expect(await store.save([local]))
        let session = FavoriteSyncSession()
        let coordinator = PersistentSyncRetryCoordinator(
            executor: PinningRetryExecutor(), stateURL: directory.appendingPathComponent("state.plist"), now: Date.init
        )
        let applied = await FavoriteSyncEngine.applyFetched(
            modifications: [remote], deletionKeys: [], session: session, localStore: store,
            coordinator: coordinator, pendingSaves: { [] },
            save: { rooms, revision in await session.save(rooms, revision: revision, to: store) }
        )
        #expect(applied)
        let result = try #require(await store.load().first)
        #expect(result.pinnedAt == (remoteIsNewer ? remote.pinnedAt : local.pinnedAt))
        #expect(result.identityUpdatedAt == Self.newer)
        #expect(result.liveState == "1")
    }

    private static func room(id: String = "room-1", userID: String? = nil, pin: Date?, updated: Date?, liveState: String? = nil, watched: String? = nil) -> LiveModel {
        var room = LiveModel(
            userName: "Fixture", roomTitle: "Room", roomCover: "", userHeadImg: "",
            liveType: LiveType(rawValue: "source-a")!, liveState: liveState,
            userId: userID ?? "user-\(id)", roomId: id, liveWatchedCount: watched, identityUpdatedAt: updated
        )
        room.pinnedAt = pin
        return room
    }
}

private actor PinningRetryExecutor: PersistentSyncRetryExecuting {
    func currentAccountScope() async throws -> String { "account-a" }
    func deleteLegacyFavorite(identity: LegacyFavoriteIdentity, shouldContinue: @escaping @Sendable () async -> Bool) async throws {}
    func execute(_ operation: PersistentSyncRetryMetadata.Operation) async throws -> PersistentSyncExecutionResult { .complete }
}
