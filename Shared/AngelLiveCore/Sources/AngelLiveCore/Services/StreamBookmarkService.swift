//
//  StreamBookmarkService.swift
//  AngelLiveCore
//
//  网络链接收藏的 CloudKit 同步服务。
//  使用独立的 CKRecord 类型 "stream_bookmarks"，与现有 favorite_streamers 分开。
//

import CloudKit
import Foundation
import Observation
import os

public extension Notification.Name {
    static let directStreamsDidChange = Notification.Name("AngelLive.DirectStreamsDidChange")
    static let directStreamCatalogChangedKey = "catalogChanged"
}

private struct BookmarkChange: Codable, Equatable {
    enum State: String, Codable, Equatable {
        case localOnly, pending, uploaded
    }

    var revision = UUID()
    var state = State.localOnly
}

private struct BookmarkSnapshot: Codable {
    var bookmarks: [StreamBookmark]
    var owner: String?
    // No duplicate URLs in the journal. A pending ID absent from bookmarks is a deletion.
    var pending: [String: BookmarkChange]
    var legacyNames: [String: Set<String>]?

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(Self.self, from: data)
        } catch DecodingError.typeMismatch(_, let context) where context.codingPath.isEmpty {
            // Older caches did not distinguish offline edits from a successful download.
            // Keep unverified entries local until matched remotely or explicitly edited.
            let legacy = try decoder.decode([StreamBookmark].self, from: data)
            var pending: [String: BookmarkChange] = [:]
            let bookmarks = legacy.filter { pending.updateValue(BookmarkChange(), forKey: $0.id) == nil }
            return Self(bookmarks: bookmarks, owner: nil, pending: pending)
        }
    }
}

/// All default handles share the journal, including legacy host-created services.
/// The main actor owns writes. The lock only publishes a revision and its immutable array.
@MainActor
private final class BookmarkJournal {
    nonisolated let changes = ObservationRegistrar()
    nonisolated let snapshot: OSAllocatedUnfairLock<(revision: UInt64, bookmarks: [StreamBookmark])>
    let cloud: any StreamBookmarkCloud
    let cacheReadable: Bool
    var owner: String?
    var pending: [String: BookmarkChange]
    var legacyNames: [String: Set<String>]
    var writes: [String: Task<Void, Error>] = [:]
    var protectedDuringFetch = Set<String>()
    var isLoading = false
    var syncError: String?
    var lastCloudSyncSuccessAt: Date?

    nonisolated init(cache: Any?, cloud: any StreamBookmarkCloud) {
        self.cloud = cloud
        let loaded: BookmarkSnapshot?
        do {
            loaded = try cache.map { value in
                guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
                return try BookmarkSnapshot.decode(data)
            }
        } catch {
            loaded = nil
            syncError = SyncError.from(error).displayText
        }
        cacheReadable = cache == nil || loaded != nil
        snapshot = OSAllocatedUnfairLock(initialState: (0, loaded?.bookmarks ?? []))
        owner = loaded?.owner
        pending = loaded?.pending ?? [:]
        legacyNames = loaded?.legacyNames ?? [:]
    }
}

@MainActor
public final class StreamBookmarkService: Observable {
    nonisolated private static let cacheKey = "AngelLive.StreamBookmarks.Cache"
    nonisolated public static let shared: StreamBookmarkService = {
        #if DEBUG
        if let configuration = UITestLaunchConfiguration.process {
            return StreamBookmarkService(journal: BookmarkJournal(
                cache: configuration.defaults.object(forKey: cacheKey), cloud: CloudKitStreamBookmarkStore()
            ))
        }
        #endif
        return StreamBookmarkService(journal: BookmarkJournal(
            cache: UserDefaults.standard.object(forKey: cacheKey), cloud: CloudKitStreamBookmarkStore()
        ))
    }()
    nonisolated private let journal: BookmarkJournal
    private var injectedDefaults: UserDefaults?
    private let now: @Sendable () -> Date

    nonisolated public convenience init() {
        self.init(journal: Self.shared.journal)
    }

    nonisolated private init(journal: BookmarkJournal, now: @escaping @Sendable () -> Date = Date.init) {
        self.journal = journal
        self.now = now
    }

    init(defaults: UserDefaults, cloud: any StreamBookmarkCloud, now: @escaping @Sendable () -> Date = Date.init) {
        journal = BookmarkJournal(cache: defaults.object(forKey: Self.cacheKey), cloud: cloud)
        injectedDefaults = defaults
        self.now = now
    }

    nonisolated public var bookmarks: [StreamBookmark] {
        journal.changes.access(self, keyPath: \.bookmarks)
        return currentBookmarksSnapshot()
    }

    public private(set) var isLoading: Bool {
        get {
            journal.changes.access(self, keyPath: \.isLoading)
            return journal.isLoading
        }
        set {
            journal.changes.withMutation(of: self, keyPath: \.isLoading) { journal.isLoading = newValue }
        }
    }

    public private(set) var syncError: String? {
        get {
            journal.changes.access(self, keyPath: \.syncError)
            return journal.syncError
        }
        set {
            journal.changes.withMutation(of: self, keyPath: \.syncError) { journal.syncError = newValue }
        }
    }

    nonisolated public func currentBookmarksSnapshot() -> [StreamBookmark] {
        versionedSnapshot().bookmarks
    }

    nonisolated func versionedSnapshot() -> (revision: UInt64, bookmarks: [StreamBookmark]) {
        journal.snapshot.withLock { $0 }
    }

    nonisolated public func bookmark(id: String) -> StreamBookmark? {
        currentBookmarksSnapshot().first { $0.id == id }
    }

    private func publish(_ items: [StreamBookmark]) {
        let previous = currentBookmarksSnapshot()
        let catalogChanged = !previous.elementsEqual(items) {
            $0.id == $1.id && $0.title == $1.title && $0.url == $1.url
        }
        journal.changes.withMutation(of: self, keyPath: \.bookmarks) {
            journal.snapshot.withLock {
                $0.revision &+= 1
                $0.bookmarks = items
            }
        }
        NotificationCenter.default.post(
            name: .directStreamsDidChange,
            object: self,
            userInfo: [Notification.Name.directStreamCatalogChangedKey: catalogChanged]
        )
    }

    private func persist() throws {
        let snapshot = BookmarkSnapshot(
            bookmarks: currentBookmarksSnapshot(), owner: journal.owner,
            pending: journal.pending, legacyNames: journal.legacyNames
        )
        #if DEBUG
        let defaults = injectedDefaults ?? UITestLaunchConfiguration.process?.defaults ?? .standard
        #else
        let defaults = injectedDefaults ?? UserDefaults.standard
        #endif
        defaults.set(try JSONEncoder().encode(snapshot), forKey: Self.cacheKey)
    }

    public func add(title: String, url: String) async {
        let bookmark = StreamBookmark(title: title, url: url)
        await recordChange(id: bookmark.id, items: [bookmark] + currentBookmarksSnapshot())
    }

    @discardableResult
    public func addOrUpdate(title: String, url: String) async -> StreamBookmark {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        var items = currentBookmarksSnapshot()
        let bookmark: StreamBookmark
        if let index = items.firstIndex(where: { $0.url.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
            items[index].title = title
            items[index].url = trimmed
            bookmark = items[index]
        } else {
            bookmark = StreamBookmark(title: title, url: trimmed)
            items.insert(bookmark, at: 0)
        }
        // Local persistence is enough to start playback. Cloud writes still use the per-ID queue.
        await recordChange(id: bookmark.id, items: items, waitForCloud: false)
        return bookmark
    }

    public func remove(_ bookmark: StreamBookmark) async {
        await recordChange(id: bookmark.id, items: currentBookmarksSnapshot().filter { $0.id != bookmark.id })
    }

    public func update(_ bookmark: StreamBookmark) async {
        var items = currentBookmarksSnapshot()
        guard let index = items.firstIndex(where: { $0.id == bookmark.id }) else { return }
        items[index] = bookmark
        await recordChange(id: bookmark.id, items: items)
    }

    public func updateLastPlayed(_ bookmark: StreamBookmark) async {
        await updateLastPlayed(id: bookmark.id, waitForCloud: true)
    }

    func updateLastPlayed(id: String, waitForCloud: Bool) async {
        var items = currentBookmarksSnapshot()
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].lastPlayedAt = Date()
        await recordChange(id: id, items: items, waitForCloud: waitForCloud)
    }

    private func verifiedOwner() async throws -> String {
        let scope = try await journal.cloud.accountScope()
        guard journal.owner == nil || journal.owner == scope else { throw CKError(.permissionFailure) }
        journal.owner = scope
        return scope
    }

    private static func cloudError(_ error: Error) -> String? {
        if (error as? CKError)?.code == .missingEntitlement { return nil }
        return SyncError.from(error).displayText
    }

    private var hasUnsentChanges: Bool {
        journal.pending.values.contains { $0.state != .uploaded }
    }

    private func recordChange(id: String, items: [StreamBookmark], waitForCloud: Bool = true) async {
        let change = BookmarkChange()
        let previousOwner = journal.owner
        journal.pending[id] = change
        if isLoading { journal.protectedDuringFetch.insert(id) }
        publish(items)
        // Keep edits available in this session without replacing an unreadable journal.
        guard journal.cacheReadable else {
            syncError = "无法读取本地直链收藏，本次更改只能暂时保留。"
            return
        }
        do {
            // Persist before looking up iCloud. Never assign an unverifiable edit to a later login.
            try persist()
        } catch {
            syncError = SyncError.from(error).displayText
            return
        }
        if waitForCloud {
            await syncChange(id: id, revision: change.revision, previousOwner: previousOwner)
        } else {
            Task { await syncChange(id: id, revision: change.revision, previousOwner: previousOwner) }
        }
    }

    private func syncChange(id: String, revision: UUID, previousOwner: String?) async {
        guard journal.pending[id]?.revision == revision else { return }
        do {
            let scope = try await verifiedOwner()
            guard journal.pending[id]?.revision == revision else { return }
            journal.pending[id]?.state = .pending
            try persist()
            try await upload(id: id, revision: revision, owner: scope)
            if !hasUnsentChanges {
                syncError = nil
                journal.lastCloudSyncSuccessAt = now()
            }
        } catch {
            guard journal.pending[id]?.revision == revision else { return }
            syncError = Self.cloudError(error)
            // A transient lookup failure is safe to retry only for the already bound account.
            if previousOwner != nil, journal.pending[id]?.state == .localOnly, SyncError.from(error).isRetryable {
                journal.pending[id]?.state = .pending
                do { try persist() } catch { syncError = SyncError.from(error).displayText }
            }
        }
    }

    private func upload(id: String, revision: UUID, owner: String) async throws {
        // Serialize only writes to the same logical bookmark. An old receipt cannot clear a newer intent.
        let previous = journal.writes[id]
        let bookmark = self.bookmark(id: id)
        let task = Task { @MainActor [cloud = journal.cloud] in
            _ = await previous?.result
            if let bookmark {
                try await cloud.upsert(bookmark, owner: owner)
            } else {
                let indexed = try await cloud.legacyRecordNames(id: id, owner: owner)
                guard self.journal.pending[id]?.revision == revision else { return }
                if !indexed.isSubset(of: self.journal.legacyNames[id] ?? []) {
                    self.journal.legacyNames[id, default: []].formUnion(indexed)
                    try self.persist()
                }
                let known = self.journal.legacyNames[id] ?? []
                try await cloud.remove(id: id, owner: owner, legacyNames: known)
                // A simultaneous full fetch may have discovered another copy while deletion ran.
                guard known == (self.journal.legacyNames[id] ?? []) else { throw CKError(.partialFailure) }
            }
        }
        journal.writes[id] = task
        defer { if journal.writes[id] == task { journal.writes[id] = nil } }
        try await task.value
        guard journal.pending[id]?.revision == revision else { return }
        journal.pending[id]?.state = .uploaded
        try persist()
    }

    /// 前台恢复时带冷却的轻量拉取；有未发送变更或上次同步失败时立即补跑。
    public func syncFromCloudIfNeeded(minInterval: TimeInterval = 60) async {
        if !hasUnsentChanges,
           syncError == nil,
           let last = journal.lastCloudSyncSuccessAt,
           now().timeIntervalSince(last) < minInterval {
            return
        }
        await syncFromCloud()
    }

    public func syncFromCloud() async {
        guard journal.cacheReadable, !isLoading else { return }
        isLoading = true
        journal.protectedDuringFetch = Set(journal.pending.compactMap { $0.value.state == .uploaded ? nil : $0.key })
        defer {
            journal.protectedDuringFetch.removeAll()
            isLoading = false
        }

        let retries = journal.pending.filter { $0.value.state == .pending && journal.writes[$0.key] == nil }
        var confirmations = [String: StreamBookmark?]()
        for (id, change) in journal.pending where change.state == .uploaded {
            confirmations.updateValue(nil, forKey: id)
        }
        for bookmark in currentBookmarksSnapshot() where journal.pending[bookmark.id]?.state == .uploaded {
            confirmations[bookmark.id] = bookmark
        }
        do {
            let previousBookmarks = currentBookmarksSnapshot()
            let previousOwner = journal.owner
            let previousPending = journal.pending
            let previousLegacyNames = journal.legacyNames

            let scope = try await verifiedOwner()
            let remote = try await journal.cloud.fetchAll(owner: scope, confirming: confirmations)
            _ = try await verifiedOwner()
            try Task.checkCancellation()

            // A successful write during this query is still newer than the query's snapshot.
            let protected = journal.protectedDuringFetch
            for id in confirmations.keys where !protected.contains(id) && !remote.stale.contains(id) {
                journal.pending[id] = nil
            }
            var merged = remote.bookmarks.filter { !protected.contains($0.key) }
            for bookmark in currentBookmarksSnapshot() where protected.contains(bookmark.id) {
                if journal.pending[bookmark.id]?.state == .localOnly,
                   let match = remote.bookmarks[bookmark.id], Self.matchesLegacy(bookmark, match) {
                    journal.pending[bookmark.id] = nil
                }
                merged[bookmark.id] = bookmark
            }
            for (id, names) in remote.legacyNames {
                if protected.contains(id), merged[id] == nil, journal.pending[id]?.state == .uploaded,
                   !names.isSubset(of: journal.legacyNames[id] ?? []) {
                    journal.pending[id]?.state = .pending
                }
                journal.legacyNames[id, default: []].formUnion(names)
            }
            journal.legacyNames = journal.legacyNames.filter { merged[$0.key] != nil || journal.pending[$0.key] != nil }
            let sorted = merged.values.sorted { ($0.addedAt, $0.id) > ($1.addedAt, $1.id) }
            let bookmarksChanged = sorted != previousBookmarks
            let journalChanged = bookmarksChanged
                || journal.owner != previousOwner
                || journal.pending != previousPending
                || journal.legacyNames != previousLegacyNames
            if bookmarksChanged {
                publish(sorted)
            }
            if journalChanged {
                try persist()
            }

            for (id, change) in retries where journal.pending[id]?.revision == change.revision {
                try Task.checkCancellation()
                do {
                    try await upload(id: id, revision: change.revision, owner: scope)
                } catch {
                    syncError = Self.cloudError(error)
                }
            }
            if !hasUnsentChanges {
                syncError = nil
                journal.lastCloudSyncSuccessAt = now()
            }
        } catch is CancellationError {
            return
        } catch {
            syncError = Self.cloudError(error)
        }
    }

    private static func matchesLegacy(_ local: StreamBookmark, _ remote: StreamBookmark) -> Bool {
        // CloudKit dates can lose sub-millisecond precision in transit.
        guard local.title == remote.title, local.url == remote.url else { return false }
        switch (local.lastPlayedAt, remote.lastPlayedAt) {
        case (nil, nil): return true
        case (let lhs?, let rhs?): return abs(lhs.timeIntervalSince(rhs)) < 0.001
        default: return false
        }
    }
}
