//
//  HistoryModel.swift
//  AngelLiveCore
//
//  Created by Claude on 11/1/25.
//

import Foundation
import SwiftUI
import Observation
import os

@Observable
public final class HistoryModel {
    private static let maxHistoryCount = 100
    private static let writes = WatchHistoryWrites { data in
        UserDefaults.shared.set(data, forKey: HistoryModel.watchListKey)
    }

    public init() {
        defaults = .shared
        writes = Self.writes
        loadWatchList()
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        // Explicit suite injection is also used to synchronously seed isolated UI tests.
        writes = defaults === UserDefaults.shared ? Self.writes : nil
        loadWatchList()
    }

    init(defaults: UserDefaults, writes: WatchHistoryWrites) {
        self.defaults = defaults
        self.writes = writes
        loadWatchList()
    }

    @ObservationIgnored
    private let defaults: UserDefaults

    private let writes: WatchHistoryWrites?
    private static let watchListKey = "SimpleLive.History.WatchList"
    private static let standaloneMigrationKey = "AngelLive.StandaloneHistory.MigratedToUnifiedHistory"

    // Some hosts still edit the public list directly before committing their changes.
    @ObservationIgnored private var hasUnsavedEdits = false
    public var watchList: [LiveModel] = [] {
        didSet { hasUnsavedEdits = true }
    }

    private func loadWatchList() {
        defer { hasUnsavedEdits = false }
        if let pending = writes?.pending {
            watchList = pending
            return
        }
        do {
            watchList = try persistedWatchList() ?? []
        } catch {
            Logger.warning("观看历史暂时无法读取")
            watchList = []
        }
    }

    private func saveWatchList() {
        if let writes {
            writes.schedule(watchList)
            hasUnsavedEdits = false
            return
        }
        guard let encoded = try? JSONEncoder().encode(watchList) else { return }
        defaults.set(encoded, forKey: Self.watchListKey)
        hasUnsavedEdits = false
    }

    /// Bypass the debounce and wait for the latest room list to reach UserDefaults.
    public nonisolated(nonsending) func flush() async {
        await writes?.flush()
    }

    /// Keep the legacy store intact. Unmatched IDs resolve through it on replay.
    @MainActor
    public func migrateStandaloneHistoryIfNeeded(
        store: StandaloneHistoryStore = StandaloneHistoryStore(),
        bookmarks: [StreamBookmark] = StreamBookmarkService.shared.currentBookmarksSnapshot()
    ) async {
        guard !defaults.bool(forKey: Self.standaloneMigrationKey), store.cacheReadable, !store.items.isEmpty else { return }
        do {
            // An unreadable watch list must never be treated as an empty destination.
            let pending = writes?.pending
            let stored = try persistedWatchList()
            let byURL = Dictionary(
                bookmarks.map { ($0.url.trimmingCharacters(in: .whitespacesAndNewlines), $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let imported = store.items.sorted { $0.playedAt > $1.playedAt }.map { item in
                let url = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
                return LiveModel.directStream(from: byURL[url] ?? item.asBookmark)
            }
            // A different window may already have committed a deletion or scheduled a newer snapshot.
            let local = pending ?? (hasUnsavedEdits ? watchList : stored ?? watchList)
            replaceHistories(local + imported)
            let expected = watchList
            await writes?.flush()
            // A superseding write, failed encode, or uncommitted save leaves migration retryable.
            guard writes?.pending == nil, try persistedWatchList() == expected else { return }
            defaults.set(true, forKey: Self.standaloneMigrationKey)
        } catch {
            Logger.warning("无法读取观看历史，暂不迁移独立播放记录")
        }
    }

    private func persistedWatchList() throws -> [LiveModel]? {
        guard let value = defaults.object(forKey: Self.watchListKey) else { return nil }
        guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode([LiveModel].self, from: data)
    }

    public func addHistory(room: LiveModel) {
        // 移除已存在的同一房间（如果有）
        watchList.removeAll { $0 == room }

        // 添加到列表开头
        watchList.insert(room, at: 0)

        // 限制历史记录数量（最多保存100条）
        if watchList.count > Self.maxHistoryCount {
            watchList = Array(watchList.prefix(Self.maxHistoryCount))
        }

        saveWatchList()
    }

    public func removeHistory(room: LiveModel) {
        watchList.removeAll { $0 == room }
        saveWatchList()
    }

    /// Replaces the history with the first occurrence of each room, in input order.
    public func replaceHistories(_ rooms: [LiveModel]) {
        var seen: Set<LiveModel> = []
        var history: [LiveModel] = []
        for room in rooms where seen.insert(room).inserted {
            history.append(room)
            if history.count == Self.maxHistoryCount { break }
        }
        watchList = history
        saveWatchList()
    }

    /// Keeps local rooms and appends new rooms in input order.
    public func mergeHistories(_ rooms: [LiveModel]) {
        replaceHistories(watchList + rooms)
    }

    /// FullUI can remove its selected category without deleting a same-room-ID record from another source.
    public func removeHistories(ids: Set<String>) {
        watchList.removeAll { ids.contains($0.id) }
        saveWatchList()
    }

    public func clearAll() {
        watchList.removeAll()
        saveWatchList()
    }
}

/// A pending snapshot outlives any window that submitted it. Writers are chained so a
/// completed encode can never land after a newer mutation, even during a forced flush.
final class WatchHistoryWrites: Sendable {
    private struct Pending {
        let rooms: [LiveModel]
        let id: UUID
        let task: Task<Void, Never>
    }

    // HistoryModel's synchronous public entry points are not actor-isolated. The lock
    // only swaps the in-memory batch and task handle. No encoding or defaults I/O inside.
    private let state = OSAllocatedUnfairLock(initialState: Pending?.none)
    private let save: @Sendable (Data) -> Void
    var pending: [LiveModel]? { state.withLock { $0?.rooms } }

    init(save: @escaping @Sendable (Data) -> Void) {
        self.save = save
    }

    func schedule(_ rooms: [LiveModel]) {
        state.withLock { current in
            current = makeBatch(rooms, previous: current, debounce: true)
        }
    }

    func flush() async {
        let task = state.withLock { current -> Task<Void, Never>? in
            guard let latest = current else { return nil }
            current = makeBatch(latest.rooms, previous: latest, debounce: false)
            return current?.task
        }
        await task?.value
    }

    private func makeBatch(_ rooms: [LiveModel], previous: Pending?, debounce: Bool) -> Pending {
        let id = UUID()
        previous?.task.cancel()
        let task = Task(priority: .utility) { [previousTask = previous?.task] in
            await previousTask?.value
            do {
                if debounce { try await Task.sleep(for: .milliseconds(150)) }
                try Task.checkCancellation()
                let encoded = try JSONEncoder().encode(rooms)
                try Task.checkCancellation()
                save(encoded)
                state.withLock { if $0?.id == id { $0 = nil } }
            } catch is CancellationError {
                // A replacement snapshot owns the write.
            } catch {
                Logger.warning("观看历史暂时无法保存")
            }
        }
        return Pending(rooms: rooms, id: id, task: task)
    }
}
