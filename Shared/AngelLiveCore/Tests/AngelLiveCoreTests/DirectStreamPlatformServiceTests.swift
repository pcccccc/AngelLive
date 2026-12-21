import CloudKit
import Foundation
import Testing
@testable import AngelLiveCore

struct OfflineBookmarkCloud: StreamBookmarkCloud {
    typealias Cursor = Int
    func accountScope() async throws -> String { throw CKError(.notAuthenticated) }
    func page(owner: String, bookmarkID: String?, cursor: Int?) async throws -> StreamBookmarkPage<Int> { throw CKError(.notAuthenticated) }
    func record(for id: CKRecord.ID) async throws -> CKRecord? { throw CKError(.notAuthenticated) }
    func save(_ record: CKRecord) async throws { throw CKError(.notAuthenticated) }
    func delete(_ id: CKRecord.ID) async throws { throw CKError(.notAuthenticated) }
}

@MainActor
@Suite("Direct stream platform")
struct DirectStreamPlatformServiceTests {
    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    @Test("bookmark upsert deduplicates trimmed URLs and advances snapshots")
    func upsertAndSnapshot() async throws {
        let suite = "DirectStreamTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmarks = StreamBookmarkService(defaults: defaults, cloud: OfflineBookmarkCloud())
        let initial = bookmarks.versionedSnapshot()
        let first = await bookmarks.addOrUpdate(title: "First", url: " https://stream.example.invalid/a \n")
        let added = bookmarks.versionedSnapshot()
        let updated = await bookmarks.addOrUpdate(title: "Updated", url: "https://stream.example.invalid/a")
        let revised = bookmarks.versionedSnapshot()
        #expect(first.id == updated.id)
        #expect(updated.url == "https://stream.example.invalid/a")
        #expect(revised.bookmarks.count == 1)
        #expect(revised.bookmarks.first?.title == "Updated")
        #expect(added.revision > initial.revision)
        #expect(revised.revision > added.revision)
        #expect(bookmarks.currentBookmarksSnapshot() == revised.bookmarks)
        let background = await Task.detached { bookmarks.versionedSnapshot() }.value
        #expect(background.revision == revised.revision && background.bookmarks == [updated])
        #expect(StreamBookmarkService(defaults: defaults, cloud: OfflineBookmarkCloud()).currentBookmarksSnapshot() == revised.bookmarks)
    }

    @Test("room and search pages use the same newest-first snapshot across page boundaries")
    func pageBoundaries() async throws {
        let suite = "DirectStreamTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let count = PlaylistPlatformService.pageSize + 1
        let items = (0..<count).map { index in
            StreamBookmark(
                id: "entry-\(index)", title: "Stream \(index)", url: "https://stream.example.invalid/\(index)",
                addedAt: Date(timeIntervalSince1970: Double(index))
            )
        }
        defaults.set(try JSONEncoder().encode(items), forKey: "AngelLive.StreamBookmarks.Cache")
        let bookmarks = StreamBookmarkService(defaults: defaults, cloud: OfflineBookmarkCloud())
        let service = DirectStreamPlatformService(bookmarks: bookmarks, fetcher: PlaylistFakeFetcher())
        let first = try decode([PluginRoomDTO].self, try await service.handle(.rooms(categoryId: "__all__", page: 1)))
        let last = try decode([PluginRoomDTO].self, try await service.handle(.rooms(categoryId: "__all__", page: 2)))
        let search = try decode([PluginRoomDTO].self, try await service.handle(.search(keyword: "stream", page: 2)))
        let overflow = try decode([PluginRoomDTO].self, try await service.handle(.search(keyword: "stream", page: .max)))
        #expect(first.count == PlaylistPlatformService.pageSize)
        #expect((first + last).map(\.roomId) == items.reversed().map(\.id))
        #expect(search.map(\.roomId) == last.map(\.roomId))
        #expect(overflow.isEmpty)
    }

    @Test("categories, search, rooms and playback use bookmark identities")
    func requests() async throws {
        let suite = "DirectStreamTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmarks = StreamBookmarkService(defaults: defaults, cloud: OfflineBookmarkCloud())
        let first = await bookmarks.addOrUpdate(title: "First", url: "https://stream.example.invalid/alpha.flv")
        let second = await bookmarks.addOrUpdate(title: "Second", url: "https://stream.example.invalid/master")
        let fetcher = PlaylistFakeFetcher()
        fetcher.set(second.url, "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\nhigh\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nlow\n")
        let service = DirectStreamPlatformService(bookmarks: bookmarks, fetcher: fetcher)
        #expect(DirectStreamPlatformIdentity.rawValue == "direct_streams")
        #expect(DirectStreamPlatformIdentity.displayName == "我的直链")
        let model = LiveModel.directStream(from: first)
        #expect(model.roomId == first.id)
        #expect(model.roomTitle == first.title)
        #expect(model.userId == first.id && model.userName == first.title)
        #expect(model.roomCover.isEmpty && model.userHeadImg.isEmpty)
        #expect(model.liveState == LiveState.live.rawValue && model.liveWatchedCount == nil)
        #expect(model.liveType == DirectStreamPlatformIdentity.liveType)

        let categories = try decode([LiveMainListModel].self, try await service.handle(.categories))
        #expect(categories.first?.subList.first?.id == "__all__")
        #expect(categories.first?.subList.first?.title == "全部直链")
        let rooms = try decode([PluginRoomDTO].self, try await service.handle(.rooms(categoryId: "__all__", page: 1)))
        #expect(rooms.map(\.roomId) == [second.id, first.id])
        let next = try decode([PluginRoomDTO].self, try await service.handle(.rooms(categoryId: "__all__", page: 2)))
        #expect(next.isEmpty)
        let byTitle = try decode([PluginRoomDTO].self, try await service.handle(.search(keyword: "fIrSt", page: 1)))
        let byURL = try decode([PluginRoomDTO].self, try await service.handle(.search(keyword: "ALPHA", page: 1)))
        #expect(byTitle.map(\.roomId) == [first.id])
        #expect(byURL.map(\.roomId) == [first.id])
        #expect(await service.originalStreamURL(roomId: first.id)?.absoluteString == first.url)
        #expect(await service.originalStreamURL(roomId: "missing") == nil)
        let detail = try decode(PluginRoomDTO.self, try await service.handle(.roomDetail(roomId: first.id)))
        #expect(detail.roomId == first.id)
        #expect(detail.roomTitle == first.title)
        let live = try decode([String: String].self, try await service.handle(.liveState(roomId: first.id)))
        let missing = try decode([String: String].self, try await service.handle(.liveState(roomId: "missing")))
        #expect(live["liveState"] == "1")
        #expect(missing["liveState"] == "0")
        let direct = try decode([LiveQualityModel].self, try await service.handle(.playback(roomId: first.id)))
        #expect(direct.first?.qualitys.first?.url == first.url)
        #expect(fetcher.requestCount(first.url) == 0)
        let hls = try decode([LiveQualityModel].self, try await service.handle(.playback(roomId: second.id)))
        #expect(hls.first?.qualitys.contains { $0.url == "https://stream.example.invalid/high" } == true)
        await #expect(throws: LiveParseError.self) { _ = try await service.handle(.playback(roomId: "missing")) }
        await service.markPlaybackStarted(roomId: first.id)
        #expect(bookmarks.bookmark(id: first.id)?.lastPlayedAt != nil)
        let reordered = try decode([PluginRoomDTO].self, try await service.handle(.rooms(categoryId: "__all__", page: 1)))
        #expect(reordered.map(\.roomId) == [first.id, second.id])
        let realtime = await bookmarks.addOrUpdate(title: "Live", url: "rtmp://stream.example.invalid/live")
        let lines = try decode([LiveQualityModel].self, try await service.handle(.playback(roomId: realtime.id)))
        #expect(lines.first?.qualitys.first?.url == realtime.url)
        #expect(fetcher.requestCount(realtime.url) == 0)
    }

    @Test("legacy history migration is idempotent and preserves the original entries")
    func historyMigration() async throws {
        let suite = "DirectStreamTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = [
            StandaloneHistoryItem(id: "legacy-a", title: "Saved", url: " https://stream.example.invalid/a ", playedAt: Date(timeIntervalSince1970: 20)),
            StandaloneHistoryItem(id: "legacy-b", title: "Unmatched", url: "https://stream.example.invalid/b", playedAt: Date(timeIntervalSince1970: 10))
        ]
        let original = try JSONEncoder().encode(legacy)
        defaults.set(original, forKey: "AngelLive.ShellHistory.Cache")
        let store = StandaloneHistoryStore(defaults: defaults, writes: .init(save: { _ in }))
        let bookmark = StreamBookmark(id: "bookmark-a", title: "Saved", url: "https://stream.example.invalid/a")
        let history = HistoryModel(defaults: defaults)
        await history.migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [bookmark])
        #expect(history.watchList.count == 2)
        #expect(history.watchList.first?.roomId == bookmark.id)
        #expect(history.watchList.last?.roomId == "legacy-b")
        #expect(store.items == legacy)
        #expect(defaults.data(forKey: "AngelLive.ShellHistory.Cache") == original)
        let imported = history.watchList
        await history.migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [bookmark])
        #expect(history.watchList == imported)
        let reopened = HistoryModel(defaults: defaults)
        await reopened.migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [bookmark])
        #expect(reopened.watchList == imported)
        let bookmarks = StreamBookmarkService(defaults: defaults, cloud: OfflineBookmarkCloud())
        let service = DirectStreamPlatformService(bookmarks: bookmarks, fetcher: PlaylistFakeFetcher(), history: store)
        #expect(await service.originalStreamURL(roomId: "legacy-b")?.absoluteString == "https://stream.example.invalid/b")
        let lines = try decode([LiveQualityModel].self, try await service.handle(.playback(roomId: "legacy-b")))
        #expect(lines.first?.qualitys.first?.url == "https://stream.example.invalid/b")
        #expect(store.items == legacy)
        #expect(bookmarks.currentBookmarksSnapshot().isEmpty)
        reopened.clearAll()
        await reopened.migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [bookmark])
        #expect(reopened.watchList.isEmpty)
        #expect(defaults.data(forKey: "AngelLive.ShellHistory.Cache") == original)
    }

    @Test("unreadable legacy data is retained and migration can retry after repair")
    func unreadableMigration() async throws {
        let suite = "DirectStreamTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "AngelLive.ShellHistory.Cache"
        let corrupt = Data("invalid".utf8)
        defaults.set(corrupt, forKey: key)
        let store = StandaloneHistoryStore(defaults: defaults, writes: .init(save: { _ in }))
        let history = HistoryModel(defaults: defaults)
        await history.migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [])
        #expect(history.watchList.isEmpty)
        #expect(defaults.data(forKey: key) == corrupt)
        let item = StandaloneHistoryItem(id: "legacy", title: "Recovered", url: "https://stream.example.invalid/a")
        defaults.set(try JSONEncoder().encode([item]), forKey: key)
        let repaired = StandaloneHistoryStore(defaults: defaults, writes: .init(save: { _ in }))
        await history.migrateStandaloneHistoryIfNeeded(store: repaired, bookmarks: [])
        #expect(history.watchList.map(\.roomId) == [item.id])
    }

    @Test("unreadable unified history is not overwritten by migration")
    func unreadableUnifiedHistory() async throws {
        let suite = "DirectStreamTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "SimpleLive.History.WatchList"
        let corrupt = Data("invalid".utf8)
        defaults.set(corrupt, forKey: key)
        let item = StandaloneHistoryItem(id: "legacy", title: "Legacy", url: "https://stream.example.invalid/a")
        defaults.set(try JSONEncoder().encode([item]), forKey: "AngelLive.ShellHistory.Cache")
        let store = StandaloneHistoryStore(defaults: defaults, writes: .init(save: { _ in }))
        await HistoryModel(defaults: defaults).migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [])
        #expect(defaults.data(forKey: key) == corrupt)
        defaults.removeObject(forKey: key)
        let repaired = HistoryModel(defaults: defaults)
        await repaired.migrateStandaloneHistoryIfNeeded(store: store, bookmarks: [])
        #expect(repaired.watchList.map(\.roomId) == [item.id])
    }
}
