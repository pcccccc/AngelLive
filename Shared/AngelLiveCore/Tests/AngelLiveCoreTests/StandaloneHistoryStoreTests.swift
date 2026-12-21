import Foundation
import Testing
import os
@testable import AngelLiveCore

@Suite @MainActor
struct StandaloneHistoryStoreTests {
    @Test
    func newestURLWinsAndTheOldestEntriesExpire() async throws {
        let suite = "StandaloneHistoryStoreTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let commits = OSAllocatedUnfairLock(initialState: [Data]())
        let writes = StandaloneHistoryStore.Writes { data in
            #expect(!Thread.isMainThread)
            commits.withLock { $0.append(data) }
        }
        do {
            let store = StandaloneHistoryStore(defaults: defaults, writes: writes)
            for index in 0...100 {
                store.addHistory(title: "Item \(index)", url: "https://example.invalid/\(index)")
            }
            store.addHistory(title: "Replayed", url: "https://example.invalid/1")
            try #require(store.items.count == 100)
            #expect(store.items.first?.title == "Replayed")
            #expect(store.items.filter { $0.url == "https://example.invalid/1" }.count == 1)
            #expect(store.items[1].title == "Item 100")
            #expect(store.items.last?.title == "Item 2")
        }
        let reopened = StandaloneHistoryStore(defaults: defaults, writes: writes)
        #expect(reopened.items.count == 100)
        #expect(commits.withLock { $0.isEmpty })
        await reopened.flush()
        let saved = commits.withLock { $0 }
        #expect(saved.count == 1)
        let data = try #require(saved.first)
        #expect(try JSONDecoder().decode([StandaloneHistoryItem].self, from: data) == reopened.items)
    }

    @Test
    func existingRecordsRoundTripAndDeletionUsesTheirID() async throws {
        let suite = "StandaloneHistoryStoreTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "AngelLive.ShellHistory.Cache"
        let legacy = #"[{"id":"item","title":"Original","url":"https://example.invalid/a","playedAt":100}]"#
        defaults.set(Data(legacy.utf8), forKey: key)
        let writes = StandaloneHistoryStore.Writes { data in
            UserDefaults(suiteName: suite)?.set(data, forKey: key)
        }
        let store = StandaloneHistoryStore(defaults: defaults, writes: writes)
        let item = try #require(store.items.first)
        #expect(item.id == "item")
        #expect(item.playedAt == Date(timeIntervalSinceReferenceDate: 100))
        store.addHistory(title: "New", url: "https://example.invalid/b")
        store.removeHistory(item)
        await store.flush()
        let reopened = StandaloneHistoryStore(defaults: defaults, writes: writes)
        #expect(reopened.items.map(\.title) == ["New"])
        reopened.clearAll()
        await reopened.flush()
        let bytes = try #require(defaults.data(forKey: key))
        #expect(try JSONDecoder().decode([StandaloneHistoryItem].self, from: bytes).isEmpty)
    }
}
