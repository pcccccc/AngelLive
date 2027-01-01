import Foundation
import SQLite3

/// 非 Sendable。连接和语句只在所属读/写 actor 的同步方法中使用。
final class GuideDatabase {
    enum Value {
        case number(Int64), string(String), null
        static func optional(_ text: String?) -> Self { text.map(Self.string) ?? .null }
        static func seconds(_ date: Date) -> Self { .number(Int64(date.timeIntervalSince1970)) }
    }

    private let handle: OpaquePointer
    private var statements: [String: Statement] = [:]

    init(_ url: URL, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let result = sqlite3_open_v2(url.path, &db, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard result == SQLITE_OK, let db else {
            sqlite3_close_v2(db)
            throw GuideIssue.database
        }
        handle = db
        sqlite3_busy_timeout(db, 1500)
        try execute("PRAGMA cache_size=-2048; PRAGMA temp_store=FILE; PRAGMA trusted_schema=OFF;")
        if !readOnly {
            try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA wal_autocheckpoint=512;")
        }
    }

    deinit {
        statements.removeAll()
        sqlite3_close_v2(handle)
    }

    static func check(_ result: Int32) throws {
        if result == SQLITE_FULL { throw GuideIssue.space }
        if result != SQLITE_OK { throw GuideIssue.database }
    }

    func execute(_ sql: String) throws {
        try Self.check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    func statement(_ sql: String) throws -> Statement {
        if let cached = statements[sql] { return cached }
        let stmt = try Statement(handle, sql)
        statements[sql] = stmt
        return stmt
    }

    func run(_ sql: String, _ values: [Value] = []) throws {
        try statement(sql).each(values) { _ in }
    }

    func scalar(_ sql: String, _ values: [Value] = []) throws -> Int64 {
        try statement(sql).first(values) { $0.int(0) } ?? 0
    }

    func transaction<T>(_ operation: () throws -> T) throws -> T {
        try execute("BEGIN")
        do {
            let result = try operation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    final class Statement {
        private let stmt: OpaquePointer

        init(_ db: OpaquePointer, _ sql: String) throws {
            var prepared: OpaquePointer?
            try GuideDatabase.check(sqlite3_prepare_v2(db, sql, -1, &prepared, nil))
            guard let prepared else { throw GuideIssue.database }
            stmt = prepared
        }

        deinit { sqlite3_finalize(stmt) }

        func int(_ index: Int32) -> Int64 { sqlite3_column_int64(stmt, index) }
        func optionalInt(_ index: Int32) -> Int64? {
            sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : int(index)
        }
        func string(_ index: Int32) -> String? {
            guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
            return String(decoding: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self)
        }

        private func bind(_ values: [Value]) throws {
            guard sqlite3_bind_parameter_count(stmt) == values.count else { throw GuideIssue.database }
            for (offset, value) in values.enumerated() {
                let i = Int32(offset + 1)
                let status: Int32
                switch value {
                case .number(let number): status = sqlite3_bind_int64(stmt, i, number)
                case .string(let text):
                    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    status = sqlite3_bind_text(stmt, i, text, Int32(text.utf8.count), transient)
                case .null: status = sqlite3_bind_null(stmt, i)
                }
                try GuideDatabase.check(status)
            }
        }

        func first<T>(_ values: [Value], _ decode: (Statement) throws -> T) throws -> T? {
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            try bind(values)
            let result = sqlite3_step(stmt)
            if result == SQLITE_ROW { return try decode(self) }
            guard result == SQLITE_DONE else { try GuideDatabase.check(result); return nil }
            return nil
        }

        func each(_ values: [Value], _ body: (Statement) throws -> Void) throws {
            defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
            try bind(values)
            while true {
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { return }
                guard result == SQLITE_ROW else { try GuideDatabase.check(result); return }
                try body(self)
            }
        }
    }
}
