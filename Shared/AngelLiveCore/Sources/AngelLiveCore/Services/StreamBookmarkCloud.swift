import CloudKit
import CryptoKit
import Foundation

typealias StreamBookmarkPage<Cursor> = (
    matchResults: [(CKRecord.ID, Result<CKRecord, Error>)],
    queryCursor: Cursor?
)

protocol StreamBookmarkCloud: Sendable {
    associatedtype Cursor: Sendable

    func accountScope() async throws -> String
    func page(owner: String, bookmarkID: String?, cursor: Cursor?) async throws -> StreamBookmarkPage<Cursor>
    func record(for id: CKRecord.ID) async throws -> CKRecord?
    func save(_ record: CKRecord) async throws
    func delete(_ id: CKRecord.ID) async throws
}

private enum BookmarkField {
    static let type = "stream_bookmarks"
    static let id = "bookmark_id"
    static let title = "title"
    static let url = "url"
    static let addedAt = "added_at"
    static let lastPlayedAt = "last_played_at"

    static func zone(owner: String) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: CKRecordZone.ID.defaultZoneName, ownerName: owner)
    }

    static func recordID(_ id: String, owner: String) -> CKRecord.ID {
        // Keep arbitrary legacy IDs within CloudKit's record-name limits and out of other record types' namespaces.
        let digest = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return CKRecord.ID(recordName: "stream_bookmark_\(digest)", zoneID: zone(owner: owner))
    }
}

struct CloudKitStreamBookmarkStore: StreamBookmarkCloud {
    typealias Cursor = CKQueryOperation.Cursor

    func accountScope() async throws -> String {
        try await LivePersistentSyncRetryExecutor().currentAccountScope()
    }

    func page(owner: String, bookmarkID: String?, cursor: Cursor?) async throws -> StreamBookmarkPage<Cursor> {
        let database = try LivePersistentSyncRetryExecutor.cloudContainer().privateCloudDatabase
        if let cursor {
            return try await database.records(continuingMatchFrom: cursor)
        }
        let predicate = bookmarkID.map { NSPredicate(format: "%K = %@", BookmarkField.id, $0) }
            ?? NSPredicate(value: true)
        let query = CKQuery(recordType: BookmarkField.type, predicate: predicate)
        return try await database.records(matching: query, inZoneWith: BookmarkField.zone(owner: owner))
    }

    func record(for id: CKRecord.ID) async throws -> CKRecord? {
        let database = try LivePersistentSyncRetryExecutor.cloudContainer().privateCloudDatabase
        do {
            return try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    func save(_ record: CKRecord) async throws {
        let database = try LivePersistentSyncRetryExecutor.cloudContainer().privateCloudDatabase
        _ = try await database.save(record)
    }

    func delete(_ id: CKRecord.ID) async throws {
        let database = try LivePersistentSyncRetryExecutor.cloudContainer().privateCloudDatabase
        try await database.deleteRecord(withID: id)
    }
}

extension StreamBookmarkCloud {
    /// A cursor or per-record failure invalidates the entire snapshot, including a deletion lookup.
    private func records(owner: String, bookmarkID: String? = nil) async throws -> [CKRecord] {
        var cursor: Cursor?
        var records: [CKRecord] = []
        repeat {
            try Task.checkCancellation()
            let page = try await page(owner: owner, bookmarkID: bookmarkID, cursor: cursor)
            for (_, result) in page.matchResults {
                let record = try result.get()
                guard record.recordType == BookmarkField.type,
                      let id = record[BookmarkField.id] as? String, !id.isEmpty,
                      bookmarkID == nil || bookmarkID == id else { throw CKError(.partialFailure) }
                records.append(record)
            }
            cursor = page.queryCursor
        } while cursor != nil
        return records
    }

    private func bookmark(_ record: CKRecord, id: String) throws -> StreamBookmark {
        guard record.recordType == BookmarkField.type, record[BookmarkField.id] as? String == id,
              let title = record[BookmarkField.title] as? String,
              let url = record[BookmarkField.url] as? String,
              let addedAt = record[BookmarkField.addedAt] as? Date,
              record[BookmarkField.lastPlayedAt] == nil || record[BookmarkField.lastPlayedAt] is Date
        else { throw CKError(.partialFailure) }
        return StreamBookmark(
            id: id, title: title, url: url, addedAt: addedAt,
            lastPlayedAt: record[BookmarkField.lastPlayedAt] as? Date
        )
    }

    func fetchAll(
        owner: String, confirming: [String: StreamBookmark?]
    ) async throws -> (bookmarks: [String: StreamBookmark], stale: Set<String>, legacyNames: [String: Set<String>]) {
        var winners: [String: CKRecord] = [:]
        var legacyNames: [String: Set<String>] = [:]
        for record in try await records(owner: owner) {
            guard let id = record[BookmarkField.id] as? String else { throw CKError(.partialFailure) }
            let stable = BookmarkField.recordID(id, owner: owner).recordName
            if record.recordID.recordName != stable {
                legacyNames[id, default: []].insert(record.recordID.recordName)
            }
            if let current = winners[id] {
                // A successful update supersedes all pre-migration records with random names.
                if current.recordID.recordName == stable { continue }
                if record.recordID.recordName != stable,
                   (record.modificationDate ?? .distantPast, record.recordID.recordName)
                    <= (current.modificationDate ?? .distantPast, current.recordID.recordName) { continue }
            }
            winners[id] = record
        }
        var bookmarks = [String: StreamBookmark]()
        for (id, record) in winners {
            bookmarks[id] = try bookmark(record, id: id)
        }

        // CloudKit queries are indexed asynchronously. A direct read distinguishes index lag
        // after our own write from a newer edit or deletion on another device.
        var stale = Set<String>()
        for (id, expected) in confirming where bookmarks[id] != expected {
            try Task.checkCancellation()
            let stable = BookmarkField.recordID(id, owner: owner)
            var latest = try await record(for: stable)
            if latest == nil, let legacy = winners[id]?.recordID, legacy.recordName != stable.recordName {
                latest = try await record(for: CKRecord.ID(recordName: legacy.recordName, zoneID: stable.zoneID))
            }
            let value = try latest.map { try bookmark($0, id: id) }
            if bookmarks[id] != value {
                stale.insert(id)
                bookmarks[id] = value
            }
        }
        return (bookmarks, stale, legacyNames)
    }

    func upsert(_ bookmark: StreamBookmark, owner: String) async throws {
        let id = BookmarkField.recordID(bookmark.id, owner: owner)
        let existing = try await record(for: id)
        if let existing, existing.recordType != BookmarkField.type || existing[BookmarkField.id] as? String != bookmark.id {
            throw CKError(.constraintViolation)
        }
        let record = existing ?? CKRecord(recordType: BookmarkField.type, recordID: id)
        record[BookmarkField.id] = bookmark.id as NSString
        record[BookmarkField.title] = bookmark.title as NSString
        record[BookmarkField.url] = bookmark.url as NSString
        record[BookmarkField.addedAt] = bookmark.addedAt as NSDate
        record[BookmarkField.lastPlayedAt] = bookmark.lastPlayedAt as NSDate?
        try await save(record)
    }

    func legacyRecordNames(id: String, owner: String) async throws -> Set<String> {
        let stable = BookmarkField.recordID(id, owner: owner)
        let matches = try await records(owner: owner, bookmarkID: id)
        var names = Set(matches.map { $0.recordID.recordName })
        names.remove(stable.recordName)
        return names
    }

    func remove(id: String, owner: String, legacyNames: Set<String>) async throws {
        let stable = BookmarkField.recordID(id, owner: owner)
        var verified: [CKRecord.ID] = []
        // The index may omit a duplicate, or still associate a reused name with this bookmark.
        // Finish verification before deleting anything so a read error leaves every copy intact.
        for name in legacyNames.sorted() {
            try Task.checkCancellation()
            let candidate = CKRecord.ID(recordName: name, zoneID: stable.zoneID)
            guard let current = try await record(for: candidate), current.recordType == BookmarkField.type,
                  current[BookmarkField.id] as? String == id else { continue }
            verified.append(candidate)
        }
        // Keep the canonical record until every legacy copy is gone. A fresh save may not yet be indexed.
        for recordID in verified + [stable] {
            try Task.checkCancellation()
            do {
                try await delete(recordID)
            } catch let error as CKError where error.code == .unknownItem {
                // A previous attempt or another device already deleted this copy.
            }
        }
    }
}
