import Foundation

struct GuideIndexState: Sendable {
    let generation: String
    let checked: Date
    let succeeded: Date
    let covers: Bool
    let validators: GuideValidators?
}

actor GuideIndexWriter {
    typealias Value = GuideDatabase.Value
    private let directory: URL
    private var connection: GuideDatabase?
    private var dbURL: URL { directory.appendingPathComponent("guide.sqlite") }

    init(directory: URL) { self.directory = directory }

    private func database() throws -> GuideDatabase {
        if let connection, FileManager.default.fileExists(atPath: dbURL.path) { return connection }
        connection = nil
        try GuideFiles.prepare(directory)
        for item in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where item.pathExtension == "partial" {
            try FileManager.default.removeItem(at: item)
        }
        let db = try GuideDatabase(dbURL)
        try GuideSchema.prepare(db)
        connection = db
        return db
    }

    func state(_ source: GuideSource, required: GuideWindow) throws -> GuideIndexState? {
        let db = try database()
        try Task.checkCancellation()
        return try db.statement("""
            SELECT active_g,checked_at,succeeded_at,retained_from,retained_to,rules_version,validator
            FROM source_state WHERE s=?
            """).first([.string(source.key)]) { row in
                let g = row.string(0)!
                let retained = GuideWindow(lower: row.int(3), upper: row.int(4))
                let usable = try row.int(5) == GuideSchema.rules && retained.covers(required)
                    && covers(db, source: source, generation: g)
                var tags: GuideValidators?
                if usable, let encrypted = row.string(6) {
                    // 验证值不可读时只允许无条件请求。
                    if let plain = try? source.privacy.open(encrypted, context: source.key + g) {
                        tags = try? JSONDecoder().decode(GuideValidators.self, from: Data(plain.utf8))
                    }
                }
                return GuideIndexState(generation: g, checked: Date(timeIntervalSince1970: Double(row.int(1))),
                                       succeeded: Date(timeIntervalSince1970: Double(row.int(2))),
                                       covers: usable, validators: tags?.empty == false ? tags : nil)
            }
    }

    /// 同一实例收缩白名单可沿用旧数据，扩张或同名频道标识变化必须重放。
    private func covers(_ db: GuideDatabase, source: GuideSource, generation: String) throws -> Bool {
        let base: [Value] = [.string(source.key), .string(generation)]
        if try db.scalar("""
            SELECT EXISTS(SELECT 1 FROM channel_binding b WHERE b.s=?1 AND b.g=?2 AND b.c IS NOT NULL
            AND NOT EXISTS(SELECT 1 FROM retained_channel r WHERE r.s=b.s AND r.g=b.g AND r.c=b.c))
            """, base) != 0 { return false }
        for (id, member) in source.members {
            let args = base + [.string(id.uuidString)]
            if try db.scalar("SELECT 1 FROM source_member WHERE s=? AND g=? AND instance_id=? AND revision=?",
                             args + [.string(member.revision)]) == 1 { continue }
            for channel in member.catalog.channels {
                try Task.checkCancellation()
                let values = args + [.string(channel.roomID), .string(member.catalog.sourceRevision),
                                     .string(GuideSource.fingerprint(channel))]
                guard try db.scalar("""
                    SELECT 1 FROM channel_binding WHERE s=? AND g=? AND instance_id=?
                    AND room_id=? AND origin=? AND fingerprint=?
                    """, values) == 1 else { return false }
            }
        }
        return true
    }

    private func encrypted(_ validators: GuideValidators, source: GuideSource, generation: String) throws -> Value {
        if validators.empty { return .null }
        let text = String(decoding: try JSONEncoder().encode(validators), as: UTF8.self)
        return .string(try source.privacy.seal(text, context: source.key + generation))
    }

    func revalidated(_ source: GuideSource, old: GuideIndexState, validators: GuideValidators, at date: Date) throws {
        let db = try database()
        guard old.covers, let previous = old.validators else { throw GuideIssue.response }
        let tags = try encrypted(previous.merging(validators), source: source, generation: old.generation)
        try Task.checkCancellation()
        try db.run("UPDATE source_state SET checked_at=?,validator=? WHERE s=? AND active_g=?",
                   [.seconds(date), tags, .string(source.key), .string(old.generation)])
        guard try db.scalar("SELECT changes()") == 1 else { throw GuideIssue.obsolete }
    }

    func publish(_ file: URL, source: GuideSource, retained: GuideWindow, validators: GuideValidators,
                 date: Date, deadline: ContinuousClock.Instant) throws -> (String, XMLTVStatistics) {
        let db = try database()
        let importer = GuideImporter(db: db, source: source, window: retained, directory: directory, deadline: deadline)
        let stats = try importer.stage(file)
        let generation = importer.generation
        let tags = try encrypted(validators, source: source, generation: generation)
        let values: [Value] = [.string(source.key), .string(generation), tags, .number(GuideSchema.rules),
                               .number(retained.lower), .number(retained.upper), .seconds(date)]
        do {
            try db.transaction {
                try Task.checkCancellation()
                try db.run("""
                    INSERT INTO source_state
                    SELECT ?1,?2,?3,?4,?5,?6,?7,?7,min(start_utc),max(coalesce(end_utc,start_utc))
                    FROM programme WHERE s=?1 AND g=?2
                    ON CONFLICT(s) DO UPDATE SET active_g=excluded.active_g,validator=excluded.validator,
                    rules_version=excluded.rules_version,retained_from=excluded.retained_from,retained_to=excluded.retained_to,
                    checked_at=excluded.checked_at,succeeded_at=excluded.succeeded_at,
                    coverage_from=excluded.coverage_from,coverage_to=excluded.coverage_to
                    """, values)
                try Task.checkCancellation()
            }
        } catch {
            try? GuideSchema.discard(db, key: source.key, generation: generation)
            throw error
        }
        // 发布已成功，回收故障交给下次启动，不把已提交的写入当作失败重发。
        Task(priority: .utility) { self.collect() }
        return (generation, stats)
    }

    private func collect() {
        guard let connection else { return }
        do { try GuideSchema.discardUnused(connection) }
        catch { Logger.warning("Guide cleanup deferred", category: .general) }
    }

    /// 首次得到完整授权集合时也要回收上次进程退出后失去引用的来源和未发布代次。
    func retainSources(_ keys: Set<String>) throws {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return }
        let db = try database()
        var unused = [String]()
        try db.statement("SELECT s FROM source_state").each([]) { row in
            if let key = row.string(0), !keys.contains(key) { unused.append(key) }
        }
        guard !unused.isEmpty else { return }
        try db.transaction {
            for key in unused {
                try db.run("DELETE FROM source_state WHERE s=?", [.string(key)])
            }
        }
        try GuideSchema.discardUnused(db)
    }

    func close() { connection = nil }

    func reconcile(_ sources: [String: GuideSource]) throws -> [String: Set<String>] {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [:] }
        let db = try database()
        return try db.transaction {
            var changes: [String: Set<String>] = [:]
            for source in sources.values {
                guard let g = try db.statement("SELECT active_g FROM source_state WHERE s=?")
                    .first([.string(source.key)], { $0.string(0)! }) else { continue }
                changes[source.key] = try GuideBindingIndex.reconcile(db, source: source, generation: g)
            }
            return changes
        }
    }
}
