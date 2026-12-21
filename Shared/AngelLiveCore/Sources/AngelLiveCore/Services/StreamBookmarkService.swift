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

private struct BookmarkChange: Codable {
    enum State: String, Codable {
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

/// Construction stays nonisolated for host state initializers. Only the main actor publishes changes.
@Observable
public final class StreamBookmarkService {
    public private(set) var bookmarks: [StreamBookmark] = []
    public private(set) var isLoading: Bool = false
    public private(set) var syncError: String?

    private static let cacheKey = "AngelLive.StreamBookmarks.Cache"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cloud: any StreamBookmarkCloud
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private var pending: [String: BookmarkChange] = [:]
    @ObservationIgnored private var legacyNames: [String: Set<String>] = [:]
    @ObservationIgnored private var writes: [String: Task<Void, Error>] = [:]
    @ObservationIgnored private var protectedDuringFetch = Set<String>()

    public convenience init() {
        self.init(defaults: .standard, cloud: CloudKitStreamBookmarkStore())
    }

    init(defaults: UserDefaults, cloud: any StreamBookmarkCloud) {
        self.defaults = defaults
        self.cloud = cloud
        guard let data = defaults.data(forKey: Self.cacheKey) else { return }
        do {
            let snapshot = try BookmarkSnapshot.decode(data)
            bookmarks = snapshot.bookmarks
            owner = snapshot.owner
            pending = snapshot.pending
            legacyNames = snapshot.legacyNames ?? [:]
        } catch {
            syncError = SyncError.from(error).displayText
        }
    }

    @MainActor
    private func persist() throws {
        let snapshot = BookmarkSnapshot(bookmarks: bookmarks, owner: owner, pending: pending, legacyNames: legacyNames)
        defaults.set(try JSONEncoder().encode(snapshot), forKey: Self.cacheKey)
    }

    @MainActor
    public func add(title: String, url: String) async {
        let bookmark = StreamBookmark(title: title, url: url)
        bookmarks.insert(bookmark, at: 0)
        await recordChange(id: bookmark.id)
    }

    @MainActor
    public func remove(_ bookmark: StreamBookmark) async {
        bookmarks.removeAll { $0.id == bookmark.id }
        await recordChange(id: bookmark.id)
    }

    @MainActor
    public func update(_ bookmark: StreamBookmark) async {
        guard let index = bookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
        bookmarks[index] = bookmark
        await recordChange(id: bookmark.id)
    }

    @MainActor
    public func updateLastPlayed(_ bookmark: StreamBookmark) async {
        guard var updated = bookmarks.first(where: { $0.id == bookmark.id }) else { return }
        updated.lastPlayedAt = Date()
        await update(updated)
    }

    @MainActor
    private func verifiedOwner() async throws -> String {
        let scope = try await cloud.accountScope()
        guard owner == nil || owner == scope else { throw CKError(.permissionFailure) }
        owner = scope
        return scope
    }

    private static func cloudError(_ error: Error) -> String? {
        if (error as? CKError)?.code == .missingEntitlement { return nil }
        return SyncError.from(error).displayText
    }

    private var hasUnsentChanges: Bool {
        pending.values.contains { $0.state != .uploaded }
    }

    @MainActor
    private func recordChange(id: String) async {
        let change = BookmarkChange()
        let previousOwner = owner
        pending[id] = change
        if isLoading { protectedDuringFetch.insert(id) }
        do {
            // Persist before looking up iCloud. Never assign an unverifiable edit to a later login.
            try persist()
            let scope = try await verifiedOwner()
            guard pending[id]?.revision == change.revision else { return }
            pending[id]?.state = .pending
            try persist()
            try await upload(id: id, revision: change.revision, owner: scope)
            if !hasUnsentChanges { syncError = nil }
        } catch {
            guard pending[id]?.revision == change.revision else { return }
            syncError = Self.cloudError(error)
            // A transient lookup failure is safe to retry only for the already bound account.
            if previousOwner != nil, pending[id]?.state == .localOnly, SyncError.from(error).isRetryable {
                pending[id]?.state = .pending
                do { try persist() } catch { syncError = SyncError.from(error).displayText }
            }
        }
    }

    @MainActor
    private func upload(id: String, revision: UUID, owner: String) async throws {
        // Serialize only writes to the same logical bookmark. An old receipt cannot clear a newer intent.
        let previous = writes[id]
        let bookmark = bookmarks.first { $0.id == id }
        let task = Task { @MainActor [cloud] in
            _ = await previous?.result
            if let bookmark {
                try await cloud.upsert(bookmark, owner: owner)
            } else {
                let indexed = try await cloud.legacyRecordNames(id: id, owner: owner)
                guard self.pending[id]?.revision == revision else { return }
                if !indexed.isSubset(of: self.legacyNames[id] ?? []) {
                    self.legacyNames[id, default: []].formUnion(indexed)
                    try self.persist()
                }
                let known = self.legacyNames[id] ?? []
                try await cloud.remove(id: id, owner: owner, legacyNames: known)
                // A simultaneous full fetch may have discovered another copy while deletion ran.
                guard known == (self.legacyNames[id] ?? []) else { throw CKError(.partialFailure) }
            }
        }
        writes[id] = task
        defer { if writes[id] == task { writes[id] = nil } }
        try await task.value
        guard pending[id]?.revision == revision else { return }
        pending[id]?.state = .uploaded
        try persist()
    }

    @MainActor
    public func syncFromCloud() async {
        guard !isLoading else { return }
        isLoading = true
        protectedDuringFetch = Set(pending.compactMap { $0.value.state == .uploaded ? nil : $0.key })
        defer {
            protectedDuringFetch.removeAll()
            isLoading = false
        }

        let retries = pending.filter { $0.value.state == .pending && writes[$0.key] == nil }
        var confirmations = [String: StreamBookmark?]()
        for (id, change) in pending where change.state == .uploaded {
            confirmations.updateValue(nil, forKey: id)
        }
        for bookmark in bookmarks where pending[bookmark.id]?.state == .uploaded {
            confirmations[bookmark.id] = bookmark
        }
        do {
            let scope = try await verifiedOwner()
            let remote = try await cloud.fetchAll(owner: scope, confirming: confirmations)
            _ = try await verifiedOwner()
            try Task.checkCancellation()

            // A successful write during this query is still newer than the query's snapshot.
            for id in confirmations.keys where !protectedDuringFetch.contains(id) && !remote.stale.contains(id) {
                pending[id] = nil
            }
            var merged = remote.bookmarks.filter { !protectedDuringFetch.contains($0.key) }
            for bookmark in bookmarks where protectedDuringFetch.contains(bookmark.id) {
                if pending[bookmark.id]?.state == .localOnly,
                   let match = remote.bookmarks[bookmark.id], Self.matchesLegacy(bookmark, match) {
                    pending[bookmark.id] = nil
                }
                merged[bookmark.id] = bookmark
            }
            for (id, names) in remote.legacyNames {
                if protectedDuringFetch.contains(id), merged[id] == nil, pending[id]?.state == .uploaded,
                   !names.isSubset(of: legacyNames[id] ?? []) {
                    pending[id]?.state = .pending
                }
                legacyNames[id, default: []].formUnion(names)
            }
            legacyNames = legacyNames.filter { merged[$0.key] != nil || pending[$0.key] != nil }
            bookmarks = merged.values.sorted { ($0.addedAt, $0.id) > ($1.addedAt, $1.id) }
            try persist()

            for (id, change) in retries where pending[id]?.revision == change.revision {
                try Task.checkCancellation()
                do {
                    try await upload(id: id, revision: change.revision, owner: scope)
                } catch {
                    syncError = Self.cloudError(error)
                }
            }
            if !hasUnsentChanges { syncError = nil }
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
