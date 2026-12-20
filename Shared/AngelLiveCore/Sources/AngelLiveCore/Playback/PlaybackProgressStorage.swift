import Foundation
import Observation

protocol PlaybackProgressKey: Hashable, Sendable {
    var isValid: Bool { get }
    var filename: String { get }
}

protocol PlaybackProgressRecord: Codable, Sendable {
    associatedtype Key: PlaybackProgressKey
    associatedtype Row: Identifiable where Row.ID == Key
    static var invalidSnapshot: any Error { get }
    var key: Key { get }
    var isValid: Bool { get }
    var lastEpisodeID: String? { get }
    var lastEpisodeCompleted: Bool { get }
    var historyHidden: Bool? { get }
    var historyRow: Row? { get }
    init(key: Key)
    mutating func setHistoryHidden(_ hidden: Bool?)
    static func precedes(_ lhs: Row, _ rhs: Row) -> Bool
}

/// All production writes, including a multi-file clear, run on the store's disk actor.
private actor PlaybackProgressDisk<Record: PlaybackProgressRecord> {
    typealias Key = Record.Key
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func read(_ key: Key) throws -> Record { try readSynchronously(key) }

    /// Only for the legacy single-record synchronous API on a cold cache.
    nonisolated func readSynchronously(_ key: Key) throws -> Record {
        do {
            let record = try decode(directory.appendingPathComponent(key.filename))
            guard record.key == key else { throw Record.invalidSnapshot }
            return record
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Record(key: key)
        }
    }

    private nonisolated func decode(_ file: URL) throws -> Record {
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file))
        guard record.isValid, file.lastPathComponent == record.key.filename else {
            throw Record.invalidSnapshot
        }
        return record
    }

    func history(excluding knownKeys: Set<Key>) -> (records: [Record], failed: Bool) {
        enumerateHistory(excluding: knownKeys)
    }

    nonisolated func enumerateHistory(excluding knownKeys: Set<Key>) -> (records: [Record], failed: Bool) {
        var records: [Record] = []
        var failed = false
        do {
            let files = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            let cached = Set(knownKeys.map(\.filename))
            for file in files where file.pathExtension == "json" && !cached.contains(file.lastPathComponent) {
                do {
                    records.append(try decode(file))
                } catch {
                    // Keep damaged or unsupported files intact. The next visit can retry them.
                    failed = true
                }
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // No history has been written yet.
        } catch {
            failed = true
        }
        return (records, failed)
    }

    func write(_ records: [Record]) -> [Key: any Error] {
        persist(records) { try $0.write(to: $1, options: .atomic) }
    }

    nonisolated func persist(_ records: [Record], write: (Data, URL) throws -> Void) -> [Key: any Error] {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return Dictionary(uniqueKeysWithValues: records.map { ($0.key, error) })
        }
        let encoder = JSONEncoder()
        var failures: [Key: any Error] = [:]
        for record in records {
            do {
                try write(encoder.encode(record), directory.appendingPathComponent(record.key.filename))
            } catch {
                failures[record.key] = error
            }
        }
        return failures
    }
}

/// Main-actor event order determines the canonical snapshot, including backward seeks.
/// Rows are patched in place on a normal sample. Only structural changes notify history observers.
@MainActor @Observable
final class PlaybackProgressStorage<Record: PlaybackProgressRecord> {
    typealias Key = Record.Key

    private struct Entry {
        var record: Record
        var dirty = false
        var lastAttempt: Date?
        var writeID: UInt = 0
        var savedVisibility: Bool?
        init(_ record: Record) {
            self.record = record
            savedVisibility = record.historyHidden
        }
    }

    private let disk: PlaybackProgressDisk<Record>
    // Injected writers belong to synchronous fixtures, which may throw back to their callers.
    private let injectedWriter: ((Data, URL) throws -> Void)?
    @ObservationIgnored private var entries: [Key: Entry] = [:]
    @ObservationIgnored private var readFailures: [Key: any Error] = [:]
    @ObservationIgnored private var rows: [Record.Row] = []
    @ObservationIgnored private var rowIndices: [Key: Int] = [:]
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var writeID: UInt = 0
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    private(set) var historyRevision: UInt = 0
    private(set) var historyReadFailed = false
    private(set) var writeFailures: [Key: any Error] = [:]

    init(directory: URL, write: ((Data, URL) throws -> Void)? = nil) {
        disk = PlaybackProgressDisk(directory: directory)
        injectedWriter = write
    }

    var historyEntries: [Record.Row] {
        _ = historyRevision
        return rows
    }

    var records: some Sequence<Record> { entries.values.lazy.map(\.record) }
    func cached(_ key: Key) -> Record? { entries[key]?.record }

    func load(_ key: Key) throws -> Record {
        guard key.isValid else { throw Record.invalidSnapshot }
        if let cached = entries[key] { return cached.record }
        if let error = readFailures[key] { throw error }
        return try accept(Result { try disk.readSynchronously(key) }, for: key)
    }

    func loadAsync(_ key: Key) async throws -> Record {
        guard key.isValid else { throw Record.invalidSnapshot }
        if let cached = entries[key] { return cached.record }
        if let error = readFailures[key] { throw error }
        let result: Result<Record, any Error>
        do { result = .success(try await disk.read(key)) }
        catch { result = .failure(error) }
        return try accept(result, for: key)
    }

    private func accept(_ result: Result<Record, any Error>, for key: Key) throws -> Record {
        if let cached = entries[key] { return cached.record }
        switch result {
        case .success(let record):
            entries[key] = Entry(record)
            readFailures[key] = nil
            if record.historyRow != nil || record.historyHidden == true { rebuildHistory() }
            return record
        case .failure(let error):
            // An unreadable file must not be overwritten by a later empty session.
            readFailures[key] = error
            throw error
        }
    }

    func loadHistory(refresh: Bool = false) async {
        guard refresh || !loaded || historyReadFailed else { return }
        if let loading {
            await loading.value
            return
        }
        let keys = Set(entries.keys)
        let task = Task {
            let result = await disk.history(excluding: keys)
            mergeHistory(result)
            loading = nil
        }
        loading = task
        await task.value
    }

    /// The isolated UI-test context is seeded synchronously before its host opens.
    func loadInjectedHistory() {
        precondition(injectedWriter != nil)
        mergeHistory(disk.enumerateHistory(excluding: Set(entries.keys)))
    }

    private func mergeHistory(_ result: (records: [Record], failed: Bool)) {
        loaded = true
        if historyReadFailed != result.failed { historyReadFailed = result.failed }
        var added = false
        // Playback may have loaded or changed a key while the directory was being enumerated.
        for record in result.records where entries[record.key] == nil {
            entries[record.key] = Entry(record)
            readFailures[record.key] = nil
            added = true
        }
        if added { rebuildHistory() }
    }

    func update(_ key: Key, playbackStarted: Bool = false, mutate: (inout Record) -> Void) throws {
        _ = try load(key)
        let previousEpisode = entries[key]?.record.lastEpisodeID
        let previousCompleted = entries[key]?.record.lastEpisodeCompleted
        mutate(&entries[key]!.record)
        entries[key]?.dirty = true
        let record = entries[key]!.record
        let row = record.historyRow
        let index = rowIndices[key]
        if playbackStarted || previousEpisode != record.lastEpisodeID ||
            previousCompleted != record.lastEpisodeCompleted || (row != nil) != (index != nil) {
            rebuildHistory()
        } else if let index, let row {
            rows[index] = row
        }
    }

    private func rebuildHistory() {
        rows = entries.values.compactMap(\.record.historyRow).sorted(by: Record.precedes)
        rowIndices = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].id, $0) })
        historyRevision &+= 1
    }

    func hide(_ keys: [Key]) throws {
        let visibleKeys = keys.filter { rowIndices[$0] != nil }
        guard !visibleKeys.isEmpty else { return }
        for key in visibleKeys { entries[key]?.record.setHistoryHidden(true) }
        if visibleKeys.count == rows.count {
            rows.removeAll()
            rowIndices.removeAll()
            historyRevision &+= 1
        } else {
            rebuildHistory()
        }
        try enqueue(visibleKeys, now: .now)
    }

    func clearHistory() throws {
        try hide(rows.map(\.id))
    }

    func migrate(_ records: [Key: Record], retrying failures: Set<Key>) throws {
        if !records.isEmpty {
            for (key, record) in records { entries[key]?.record = record }
            rebuildHistory()
        }
        try enqueue(Array(records.keys) + failures, now: .now)
    }

    func flush(_ key: Key, now: Date, periodic: Bool = false) throws {
        _ = try load(key)
        guard let entry = entries[key], entry.dirty else { return }
        if periodic, let previous = entry.lastAttempt, now.timeIntervalSince(previous) < 5 { return }
        try enqueue([key], now: now)
    }

    private func enqueue(_ keys: [Key], now: Date) throws {
        guard !keys.isEmpty else { return }
        writeID &+= 1
        let id = writeID
        let records = keys.compactMap { key -> Record? in
            entries[key]?.dirty = false
            entries[key]?.lastAttempt = now
            entries[key]?.writeID = id
            return entries[key]?.record
        }
        if let injectedWriter {
            let failures = disk.persist(records, write: injectedWriter)
            finish(id, records: records, failures: failures)
            if let error = failures.values.first { throw error }
            return
        }
        // Actor mailboxes do not guarantee FIFO across separate Tasks. Chain submissions
        // explicitly. Keep the batch alive even if the originating player closes immediately.
        pending = Task(priority: .utility) { [pending] in
            await pending?.value
            let failures = await self.disk.write(records)
            self.finish(id, records: records, failures: failures)
            if self.writeID == id { self.pending = nil }
        }
    }

    private func finish(_ id: UInt, records: [Record], failures: [Key: any Error]) {
        var visibilityChanged = false
        for record in records {
            let key = record.key
            if failures[key] == nil {
                entries[key]?.savedVisibility = record.historyHidden
                if writeFailures[key] != nil { writeFailures[key] = nil }
            } else if entries[key]?.writeID == id {
                writeFailures[key] = failures[key]
                entries[key]?.dirty = true
                // Restore only the failed visibility change, never the old position.
                if let entry = entries[key], entry.record.historyHidden != entry.savedVisibility {
                    entries[key]?.record.setHistoryHidden(entry.savedVisibility)
                    visibilityChanged = true
                }
            }
        }
        if visibilityChanged { rebuildHistory() }
    }

    func flushPendingWrites() async throws {
        await pending?.value
        if let failure = writeFailures.values.first { throw failure }
    }
}
