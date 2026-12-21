import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

@MainActor
private final class BookmarkCloudFixture: StreamBookmarkCloud {
    typealias Cursor = Int
    enum Failure { case cursor, record, malformed }

    var account = "account-a"
    var accountFailure: CKError.Code?
    var queryFailure: Failure?
    var failingRead: String?
    var failSaves = false
    var failDeletes = false
    var records = [String: CKRecord]()
    var index: [CKRecord]?
    var pages = [Int]()
    var saves = [CKRecord.ID]()
    var deletes = [String]()
    var duringFetch: (@MainActor () async -> Void)?
    var duringSave: (@MainActor () async -> Void)?

    func seed(_ bookmark: StreamBookmark, name: String) {
        let record = CKRecord(recordType: "stream_bookmarks", recordID: CKRecord.ID(recordName: name))
        record["bookmark_id"] = bookmark.id as NSString
        record["title"] = bookmark.title as NSString
        record["url"] = bookmark.url as NSString
        record["added_at"] = bookmark.addedAt as NSDate
        record["last_played_at"] = bookmark.lastPlayedAt as NSDate?
        records[name] = record
    }

    func accountScope() async throws -> String {
        if let accountFailure { throw CKError(accountFailure) }
        return account
    }

    func page(owner: String, bookmarkID: String?, cursor: Int?) async throws -> StreamBookmarkPage<Int> {
        #expect(owner == account)
        let position = cursor ?? 0
        pages.append(position)
        let matches = (index ?? Array(records.values))
            .filter { bookmarkID == nil || $0["bookmark_id"] as? String == bookmarkID }
            .sorted { $0.recordID.recordName < $1.recordID.recordName }
        guard position < matches.count else { return ([], nil) }
        let record = try #require(matches[position].copy() as? CKRecord)
        if bookmarkID == nil, let callback = duringFetch {
            duringFetch = nil
            await callback()
        }
        if position == 1 {
            switch queryFailure {
            case .cursor: throw CKError(.networkFailure)
            case .record: return ([(record.recordID, .failure(CKError(.unknownItem)))], nil)
            case .malformed: record["bookmark_id"] = nil
            case nil: break
            }
        }
        return ([(record.recordID, .success(record))], position + 1 < matches.count ? position + 1 : nil)
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord? {
        #expect(id.zoneID.ownerName == account)
        if failingRead == id.recordName { throw CKError(.networkFailure) }
        return records[id.recordName]?.copy() as? CKRecord
    }

    func save(_ record: CKRecord) async throws {
        #expect(record.recordID.zoneID.ownerName == account)
        saves.append(record.recordID)
        if let callback = duringSave {
            duringSave = nil
            await callback()
        }
        if failSaves { throw CKError(.networkFailure) }
        records[record.recordID.recordName] = record
    }

    func delete(_ id: CKRecord.ID) async throws {
        #expect(id.zoneID.ownerName == account)
        deletes.append(id.recordName)
        if failDeletes { throw CKError(.networkFailure) }
        if records.removeValue(forKey: id.recordName) == nil { throw CKError(.unknownItem) }
    }
}

@MainActor
@Suite("Stream bookmark CloudKit integrity")
final class StreamBookmarkServiceTests {
    private let suite = "StreamBookmarkServiceTests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let cloud = BookmarkCloudFixture()
    private let a = StreamBookmark(id: "source-a", title: "A", url: "https://a.example.invalid",
                                   addedAt: Date(timeIntervalSince1970: 10))
    private let b = StreamBookmark(id: "source-b", title: "B", url: "https://b.example.invalid",
                                   addedAt: Date(timeIntervalSince1970: 20))

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suite)
    }

    private func service() -> StreamBookmarkService {
        StreamBookmarkService(defaults: defaults, cloud: cloud)
    }

    @Test("local add, update and removal each publish the new bookmark snapshot")
    func localChangesNotify() async {
        let service = service()
        await confirmation("local changes", expectedCount: 3) { changed in
            let token = NotificationCenter.default.addObserver(
                forName: .directStreamsDidChange, object: service, queue: nil
            ) { _ in changed() }
            defer { NotificationCenter.default.removeObserver(token) }
            let inserted = await service.addOrUpdate(title: a.title, url: a.url)
            var edited = inserted
            edited.title = "Edited"
            await service.update(edited)
            #expect(service.bookmark(id: inserted.id) == edited)
            #expect(cloud.records.values.contains { $0["title"] as? String == "Edited" })
            await service.remove(edited)
            #expect(service.currentBookmarksSnapshot().isEmpty)
            #expect(cloud.records.isEmpty)
        }
    }

    @Test("cloud merges publish a new snapshot and change notification")
    func cloudMergePublishesSnapshot() async {
        let service = service()
        let before = service.versionedSnapshot()
        cloud.seed(a, name: "legacy-a")
        await confirmation("bookmark snapshot changed") { changed in
            let token = NotificationCenter.default.addObserver(
                forName: .directStreamsDidChange, object: service, queue: nil
            ) { _ in changed() }
            defer { NotificationCenter.default.removeObserver(token) }
            await service.syncFromCloud()
        }
        let after = service.versionedSnapshot()
        #expect(after.revision > before.revision)
        #expect(after.bookmarks == [a])
        #expect(service.currentBookmarksSnapshot() == [a])
    }

    #if os(macOS)
    @Test("unsigned helpers keep bookmarks local and never construct a CloudKit container for plugin sources")
    func unentitledLocalOnly() async throws {
        guard !LivePersistentSyncRetryExecutor.hasCloudKitContainerEntitlement else { return }
        let service = StreamBookmarkService(defaults: defaults, cloud: CloudKitStreamBookmarkStore())
        await service.add(title: a.title, url: a.url)
        let bookmark = try #require(service.bookmarks.first)
        await service.updateLastPlayed(bookmark)
        await service.syncFromCloud()
        #expect(service.bookmarks.first?.lastPlayedAt != nil)
        #expect(self.service().bookmarks == service.bookmarks)
        await service.remove(bookmark)
        #expect(service.syncError == nil)
        #expect(self.service().bookmarks.isEmpty)
        let sources = PluginSourceSyncService()
        await sources.checkCloudForSources()
        #expect(!sources.hasSyncedSources && sources.syncedSourceURLs.isEmpty)
        for urls in [[a.url], []] {
            let outcome = await PluginSourceSyncService.syncToCloudStatic(sourceURLs: urls)
            #expect(outcome.error?.kind == .permission)
        }
    }
    #endif

    @Test("a failed edit preserves the old cloud copy and later edits use one stable ID")
    func nonDestructiveUpdate() async throws {
        cloud.seed(a, name: "legacy")
        let service = service()
        await service.syncFromCloud()
        var edited = a
        edited.title = "edited"
        edited.lastPlayedAt = b.addedAt
        cloud.failSaves = true
        await service.update(edited)
        let stable = try #require(cloud.saves.first)
        #expect(cloud.records["legacy"]?["title"] as? String == a.title)
        #expect(cloud.deletes.isEmpty)
        #expect(service.syncError != nil)
        cloud.failSaves = false
        await service.syncFromCloud()
        #expect(cloud.records[stable.recordName]?["last_played_at"] as? Date == b.addedAt)
        edited.lastPlayedAt = nil
        await service.update(edited)
        #expect(cloud.records[stable.recordName]?["last_played_at"] == nil)
        #expect(cloud.saves == [stable, stable, stable])
        cloud.failSaves = true
        await service.update(a)
        #expect(cloud.records[stable.recordName]?["title"] as? String == edited.title)
        #expect(cloud.deletes.isEmpty)
    }

    @Test("all pages must succeed before replacing cached entries or removing a legacy duplicate")
    func paginationAndPerRecordFailures() async {
        cloud.seed(a, name: "legacy-a")
        cloud.seed(a, name: "legacy-a-copy")
        cloud.seed(b, name: "legacy-b")
        let service = service()
        await service.syncFromCloud()
        #expect(cloud.pages == [0, 1, 2])
        #expect(service.bookmarks == [b, a])
        cloud.records["legacy-b"] = nil
        for failure in [BookmarkCloudFixture.Failure.cursor, .record, .malformed] {
            cloud.queryFailure = failure
            await service.syncFromCloud()
            #expect(service.bookmarks == [b, a])
            #expect(service.syncError != nil)
            #expect(!service.isLoading)
        }
        await service.remove(a)
        #expect(cloud.deletes.isEmpty)
        #expect(self.service().bookmarks == [b])
        cloud.queryFailure = nil
        await service.syncFromCloud()
        #expect(service.bookmarks.isEmpty)
        #expect(cloud.records.isEmpty)
        #expect(Set(cloud.deletes).isSuperset(of: ["legacy-a", "legacy-a-copy"]))
    }

    @Test("offline add, edit and deletion survive restart, a partial query, account switches and partial retry")
    func offlineChangesAreBoundToOwner() async throws {
        cloud.seed(a, name: "legacy-a")
        cloud.seed(b, name: "legacy-b")
        let service = service()
        await service.syncFromCloud()
        cloud.accountFailure = .networkUnavailable
        var edited = a
        edited.title = "edited"
        await service.update(edited)
        await service.remove(b)
        await service.add(title: "C", url: "https://c.example.invalid")
        let added = try #require(service.bookmarks.first)
        let resumed = self.service()
        #expect(resumed.bookmarks == [added, edited])
        cloud.accountFailure = nil
        cloud.account = "account-b"
        await resumed.syncFromCloud()
        #expect(resumed.bookmarks == [added, edited])
        #expect(cloud.saves.isEmpty && cloud.deletes.isEmpty)
        cloud.account = "account-a"
        cloud.queryFailure = .record
        await resumed.syncFromCloud()
        #expect(resumed.bookmarks == [added, edited])
        #expect(cloud.saves.isEmpty && cloud.deletes.isEmpty)
        cloud.queryFailure = nil
        cloud.failDeletes = true
        await resumed.syncFromCloud()
        #expect(cloud.saves.count == 2)
        #expect(resumed.syncError != nil)
        cloud.failDeletes = false
        let retried = self.service()
        await retried.syncFromCloud()
        await retried.syncFromCloud()
        #expect(retried.bookmarks == [added, edited])
        #expect(retried.syncError == nil)
        #expect(cloud.records["legacy-b"] == nil)
        #expect(cloud.saves.count == 2)
    }

    @Test("a later login never acquires an offline change made without a verified owner")
    func unboundChangesStayLocal() async {
        cloud.accountFailure = .notAuthenticated
        await service().add(title: a.title, url: a.url)
        cloud.accountFailure = nil
        cloud.seed(b, name: "legacy-b")
        let resumed = service()
        await resumed.syncFromCloud()
        #expect(resumed.bookmarks.map(\.title) == [a.title, b.title])
        #expect(cloud.saves.isEmpty && cloud.deletes.isEmpty)
    }

    @Test("legacy array entries reconcile after date rounding and retain unpushed entries")
    func legacyCacheMigration() async throws {
        var legacy = a
        legacy.lastPlayedAt = a.addedAt.addingTimeInterval(0.0001)
        defaults.set(try JSONEncoder().encode([legacy, b]), forKey: "AngelLive.StreamBookmarks.Cache")
        var rounded = legacy
        rounded.lastPlayedAt = a.addedAt
        cloud.seed(rounded, name: "legacy-a")
        let service = service()
        await service.syncFromCloud()
        #expect(service.bookmarks.map(\.id) == [b.id, a.id])
        cloud.records.removeAll()
        await service.syncFromCloud()
        #expect(self.service().bookmarks == [b])
        #expect(cloud.saves.isEmpty)
    }

    @Test("a lagging query cannot erase a confirmed addition or resurrect a confirmed removal")
    func indexLagAcrossRestarts() async throws {
        cloud.index = []
        await service().add(title: a.title, url: a.url)
        let service = self.service()
        let bookmark = try #require(service.bookmarks.first)
        await service.syncFromCloud()
        await service.syncFromCloud()
        #expect(service.bookmarks == [bookmark])
        cloud.index = Array(cloud.records.values)
        await service.syncFromCloud()
        await service.remove(bookmark)
        let resumed = self.service()
        await resumed.syncFromCloud()
        await resumed.syncFromCloud()
        #expect(resumed.bookmarks.isEmpty)
        #expect(cloud.saves.count == 1 && cloud.deletes.count == 1)
    }

    @Test("legacy duplicates missing from the deletion index stay deleted across restarts")
    func laggingLegacyDeletion() async {
        cloud.seed(a, name: "legacy-a")
        cloud.seed(a, name: "legacy-a-copy")
        await service().syncFromCloud()
        cloud.index = []
        let resumed = service()
        #expect(resumed.bookmarks == [a])
        await resumed.remove(a)
        await resumed.syncFromCloud()
        #expect(cloud.records.isEmpty)
        cloud.index = nil
        let restored = service()
        await restored.syncFromCloud()
        #expect(restored.bookmarks.isEmpty)
        #expect(Set(cloud.deletes).isSuperset(of: ["legacy-a", "legacy-a-copy"]))
    }

    @Test("a missing duplicate must be verified before any delete and a reassigned name is protected")
    func legacyDeletionVerification() async throws {
        cloud.seed(a, name: "legacy-a")
        cloud.seed(a, name: "legacy-a-copy")
        let service = service()
        await service.syncFromCloud()
        cloud.index = [try #require(cloud.records["legacy-a"])]
        cloud.failingRead = "legacy-a-copy"
        await service.remove(a)
        #expect(cloud.deletes.isEmpty)
        #expect(service.syncError != nil)
        cloud.index = []
        cloud.failingRead = nil
        cloud.seed(b, name: "legacy-a-copy")
        await self.service().syncFromCloud()
        #expect(cloud.records["legacy-a"] == nil)
        #expect(!cloud.deletes.contains("legacy-a-copy"))
        cloud.index = nil
        let restored = self.service()
        await restored.syncFromCloud()
        #expect(restored.bookmarks == [b])
    }

    @Test("a duplicate first discovered during a failed deletion survives an empty index on retry")
    func persistLegacyNamesBeforeDelete() async {
        cloud.seed(a, name: "legacy-a")
        let service = service()
        await service.syncFromCloud()
        cloud.seed(a, name: "legacy-a-copy")
        cloud.failDeletes = true
        await service.remove(a)
        #expect(service.syncError != nil)
        #expect(cloud.records.count == 2)
        cloud.index = []
        cloud.failDeletes = false
        let resumed = self.service()
        await resumed.syncFromCloud()
        #expect(cloud.records.isEmpty)
        #expect(resumed.syncError == nil)
        cloud.index = nil
        await resumed.syncFromCloud()
        #expect(resumed.bookmarks.isEmpty)
    }

    @Test("a stale fetch merges unrelated records without reverting completed local writes")
    func concurrentMutation() async {
        cloud.seed(a, name: "legacy-a")
        cloud.seed(b, name: "legacy-b")
        let service = service()
        await service.syncFromCloud()
        let c = StreamBookmark(id: "source-c", title: "C", url: "https://c.example.invalid",
                               addedAt: Date(timeIntervalSince1970: 30))
        cloud.seed(c, name: "legacy-c")
        cloud.index = Array(cloud.records.values)
        var edited = a
        edited.title = "edited"
        cloud.duringFetch = {
            await service.update(edited)
            await service.remove(self.b)
            await service.add(title: "D", url: "https://d.example.invalid")
        }
        await service.syncFromCloud()
        #expect(service.bookmarks.map(\.title) == ["D", c.title, edited.title])
        #expect(self.service().bookmarks == service.bookmarks)
    }

    @Test("a late edit receipt cannot clear a newer pending deletion")
    func staleWriteReceipt() async {
        cloud.seed(a, name: "legacy-a")
        let service = service()
        await service.syncFromCloud()
        cloud.duringSave = {
            self.cloud.accountFailure = .networkUnavailable
            await service.remove(self.a)
            self.cloud.accountFailure = nil
        }
        await service.updateLastPlayed(a)
        let resumed = self.service()
        await resumed.syncFromCloud()
        #expect(resumed.bookmarks.isEmpty)
        #expect(cloud.records.isEmpty)
    }
}
