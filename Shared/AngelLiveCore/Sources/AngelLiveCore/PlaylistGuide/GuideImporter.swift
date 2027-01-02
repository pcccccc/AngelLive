import Foundation

/// 每次导入独占一个未发布的代次。批量提交期间查询仍只读 source_state.active_g。
final class GuideImporter: XMLTVConsumer {
    typealias Value = GuideDatabase.Value
    private let db: GuideDatabase
    private let source: GuideSource
    private let window: GuideWindow
    private let pair: [Value]
    private let deadline: ContinuousClock.Instant
    private let directory: URL
    private var pending = 0
    private var bytes = 0
    private var channelCount: Int64 = 0
    private var lookupCache: [String: Int64] = [:]
    private var synthetic = false
    private var began = false
    private var replay = false
    let generation: String

    init(db: GuideDatabase, source: GuideSource, window: GuideWindow, directory: URL, deadline: ContinuousClock.Instant) {
        self.db = db
        self.source = source
        self.window = window
        self.directory = directory
        self.deadline = deadline
        generation = UUID().uuidString
        pair = [.string(source.key), .string(generation)]
    }

    func stage(_ file: URL) throws -> XMLTVStatistics {
        try db.run("INSERT INTO import_run VALUES(?,?)", pair)
        do {
            try db.execute("""
                DROP TABLE IF EXISTS temp.boundary;
                DROP TABLE IF EXISTS temp.parts;
                CREATE TEMP TABLE boundary(c INTEGER PRIMARY KEY, start INTEGER NOT NULL);
                CREATE TEMP TABLE parts(c INTEGER, start INTEGER, idx INTEGER, title TEXT, PRIMARY KEY(c,start,idx)) WITHOUT ROWID;
                BEGIN;
                """)
            var stats = try XMLTVReader(window: window, consumer: self).read(file, deadline: deadline)
            if stats.lateDeclarations {
                replay = true
                stats = try XMLTVReader(window: window, consumer: self, replay: true).read(file, deadline: deadline)
                stats.lateDeclarations = true
            }
            guard stats.matches == 0 || stats.invalid < stats.matches else { throw GuideIssue.emptyImport }
            if stats.retained == 0, stats.outside == 0 {
                let old = try db.scalar("""
                    SELECT EXISTS(SELECT 1 FROM programme p JOIN source_state a ON p.s=a.s AND p.g=a.active_g
                    WHERE p.s=?1 LIMIT 1)
                    """, [.string(source.key)])
                let bound = try db.scalar("SELECT EXISTS(SELECT 1 FROM channel_binding WHERE s=? AND g=? AND c IS NOT NULL)", pair)
                if old != 0 && (stats.programmes == 0 || bound != 0) { throw GuideIssue.emptyImport }
            }
            if synthetic {
                try db.run("""
                    UPDATE channel_binding SET c=NULL,confidence=?3 WHERE s=?1 AND g=?2
                    AND c IS NOT NULL AND c NOT IN (SELECT c FROM guide_channel WHERE s=?1 AND g=?2 AND conflict=2)
                    """, pair + [.number(Int64(GuideMatch.unmatched.rawValue))])
            }
            try normalize()
            try checkBudget()
            try db.execute("COMMIT; DROP TABLE temp.boundary; DROP TABLE temp.parts;")
            return stats
        } catch {
            try? db.execute("ROLLBACK")
            try? GuideSchema.discard(db, key: source.key, generation: generation)
            throw error
        }
    }

    private func checkBudget() throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw GuideIssue.limit }
        try GuideFiles.checkSpace(at: directory)
        #if os(macOS)
        let limit: Int64 = 256 << 20
        #else
        let limit: Int64 = 128 << 20
        #endif
        let used = try db.scalar("PRAGMA page_count") - db.scalar("PRAGMA freelist_count")
        guard try used * db.scalar("PRAGMA page_size") <= limit else { throw GuideIssue.space }
    }

    private func batch(_ size: Int = 0) throws {
        pending += 1
        bytes += size
        guard pending >= 256 || bytes >= 1 << 20 else { return }
        try checkBudget()
        try db.execute("COMMIT; BEGIN")
        pending = 0
        bytes = 0
    }

    func declare(_ channel: XMLTVChannel) throws {
        if began && !replay {
            // 延迟声明只回放一次。同一输入仍在受保护的暂存文件中。
            began = false
            for table in ["channel_binding", "source_member", "programme", "binding_revision", "retained_channel"] {
                try db.run("DELETE FROM \(table) WHERE s=? AND g=?", pair)
            }
            try db.execute("DELETE FROM temp.boundary; DELETE FROM temp.parts;")
            if synthetic {
                for table in ["guide_channel", "channel_alias"] {
                    try db.run("DELETE FROM \(table) WHERE s=? AND g=?", pair)
                }
                synthetic = false
                channelCount = 0
            }
            lookupCache.removeAll()
        }
        let existing = try db.scalar("SELECT c FROM guide_channel WHERE s=? AND g=? AND xml_id=?",
                                     pair + [.string(channel.id)])
        let c: Int64
        if existing > 0 {
            c = existing
            if !channel.aliases.isEmpty {
                let hasAliases = try db.scalar(
                    "SELECT EXISTS(SELECT 1 FROM channel_alias WHERE s=? AND g=? AND kind=? AND c=?)",
                    pair + [.number(Int64(GuideNameNormalizer.Kind.name.rawValue)), .number(c)]
                )
                var common = false
                for alias in channel.aliases {
                    if try candidates(.name, GuideNameNormalizer.name(alias)).contains(c) { common = true; break }
                }
                if hasAliases != 0 && !common {
                    try db.run("UPDATE guide_channel SET conflict=1 WHERE s=? AND g=? AND c=?", pair + [.number(c)])
                }
            }
        } else {
            channelCount += 1
            c = channelCount
            let logo = try channel.logo.map { try source.privacy.seal($0, context: source.key + generation) }
            try db.run("INSERT INTO guide_channel VALUES(?,?,?,?,0,?)",
                       pair + [.number(c), .string(channel.id), .optional(logo)])
            try alias(.normalizedID, GuideNameNormalizer.id(channel.id), c)
        }
        if let first = channel.aliases.first {
            try db.run("INSERT OR IGNORE INTO channel_alias VALUES(?,?,-1,?,?)",
                       pair + [.string(first), .number(c)])
        }
        for name in channel.aliases {
            for (kind, text) in GuideNameNormalizer.variants(name) where !text.isEmpty {
                try alias(kind, text, c)
            }
        }
        try batch(channel.aliases.reduce(0) { $0 + $1.utf8.count * 3 })
    }

    private func alias(_ kind: ChannelMatcher.Kind, _ value: String, _ c: Int64) throws {
        try db.run("INSERT OR IGNORE INTO channel_alias VALUES(?,?,?,?,?)",
                   pair + [.number(Int64(kind.rawValue)), .string(value), .number(c)])
    }

    private func candidates(_ kind: ChannelMatcher.Kind, _ text: String) throws -> [Int64] {
        if kind == .exactID {
            let match = try db.scalar("""
                SELECT CASE WHEN conflict=1 THEN -c ELSE c END FROM guide_channel WHERE s=? AND g=? AND xml_id=?
                """, pair + [.string(text)])
            return match == 0 ? [] : [match]
        }
        var ids: [Int64] = []
        try db.statement("""
            SELECT CASE WHEN d.conflict=1 THEN -a.c ELSE a.c END
            FROM channel_alias a JOIN guide_channel d USING(s,g,c)
            WHERE a.s=? AND a.g=? AND a.kind=? AND a.alias=? LIMIT 2
            """).each(pair + [.number(Int64(kind.rawValue)), .string(text)]) { ids.append($0.int(0)) }
        return ids
    }

    func beginProgrammes() throws {
        synthetic = channelCount == 0
        if synthetic {
            for member in source.members.values {
                for entry in member.overrides.values where !entry.stale {
                    if case .manual(let key, let identifier) = entry.choice, key == source.key {
                        try declare(.init(id: identifier))
                    }
                }
                for channel in member.catalog.channels {
                    if let id = channel.metadata.tvgID, id.utf8.count <= 512 { try declare(.init(id: id)) }
                }
            }
        }
        began = true
        for (id, member) in source.members {
            try db.run("INSERT INTO source_member VALUES(?,?,?,?)", pair + [.string(id.uuidString), .string(member.revision)])
            for channel in member.catalog.channels {
                let match = try ChannelMatcher.resolve(channel, exactOnly: synthetic, lookup: candidates)
                let values: [Value] = [.string(member.catalog.sourceRevision), .string(GuideSource.fingerprint(channel)),
                                       match.channel.map(Value.number) ?? .null, .number(Int64(match.grade.rawValue)),
                                       match.evidence.map { .number(Int64($0.rawValue)) } ?? .null]
                try db.run("""
                    INSERT OR IGNORE INTO channel_binding VALUES(?,?,?,?,?,?,?,?,?)
                    """, [.string(id.uuidString), .string(channel.roomID)] + pair + values)
                try batch()
            }
        }
        // 保留自动目标，恢复自动时不需要再次下载。
        try retainBindings()
        _ = try GuideBindingIndex.reconcile(db, source: source, generation: generation)
        try retainBindings()
    }

    private func retainBindings() throws {
        try db.run("""
            INSERT OR IGNORE INTO retained_channel SELECT s,g,c FROM channel_binding
            WHERE s=? AND g=? AND c IS NOT NULL
            """, pair)
    }

    func identify(_ id: String) throws -> Int64? {
        if let cached = lookupCache[id] { return cached == 0 ? nil : cached }
        let c = try db.scalar("""
            SELECT c FROM guide_channel AS d WHERE d.s=?1 AND d.g=?2 AND d.xml_id=?3
            AND EXISTS(SELECT 1 FROM retained_channel b WHERE b.s=?1 AND b.g=?2 AND b.c=d.c)
            """, pair + [.string(id)])
        if lookupCache.count >= 4096 { lookupCache.removeAll(keepingCapacity: true) }
        lookupCache[id] = c
        if synthetic, c != 0 {
            try db.run("UPDATE guide_channel SET conflict=2 WHERE s=? AND g=? AND c=?", pair + [.number(c)])
        }
        return c == 0 ? nil : c
    }

    func boundary(channel: Int64, start: Int64) throws {
        try db.run("""
            INSERT INTO temp.boundary VALUES(?,?) ON CONFLICT(c) DO UPDATE SET start=min(start,excluded.start)
            """, [.number(channel), .number(start)])
        try batch()
    }

    func append(channel: Int64, slot: ProgrammeSlot) throws {
        let icon = try slot.icon.map { try source.privacy.seal($0, context: source.key + generation) }
        let values: [Value] = [.number(channel), .number(slot.start), slot.stop.map(Value.number) ?? .null,
                               .number(Int64(slot.stop == nil ? ProgrammeEnd.unknown.rawValue : ProgrammeEnd.explicit.rawValue)),
                               .string(slot.title), .optional(slot.subtitle), .optional(slot.brief), .optional(icon),
                               .number(Int64(slot.precedence))]
        try db.run("""
            INSERT INTO programme VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(s,g,c,start_utc) DO UPDATE SET
            end_utc=excluded.end_utc,end_kind=excluded.end_kind,title=excluded.title,
            subtitle=excluded.subtitle,brief=excluded.brief,icon_ref=excluded.icon_ref,priority=excluded.priority
            WHERE excluded.priority>programme.priority
            """, pair + values)
        if let index = slot.part {
            try db.run("INSERT OR IGNORE INTO temp.parts VALUES(?,?,?,?)",
                       [.number(channel), .number(slot.start), .number(Int64(index)), .string(slot.title)])
        }
        try batch(slot.title.utf8.count + (slot.brief?.utf8.count ?? 0) + (icon?.utf8.count ?? 0))
    }

    private func normalize() throws {
        typealias Row = (channel: Int64, start: Int64, end: Int64?)
        var previous: Row?
        let parts = try db.scalar("SELECT EXISTS(SELECT 1 FROM temp.parts)") != 0
        while true {
            var rows: [Row] = []
            try db.statement("""
                SELECT c,start_utc,end_utc FROM programme WHERE s=?1 AND g=?2 AND (c,start_utc)<(?3,?4)
                ORDER BY c DESC,start_utc DESC LIMIT 256
                """).each(pair + [.number(previous?.channel ?? .max), .number(previous?.start ?? .max)]) {
                    rows.append(($0.int(0), $0.int(1), $0.optionalInt(2)))
                }
            if rows.isEmpty { break }
            for row in rows {
                let next: Int64?
                if previous?.channel == row.channel {
                    next = previous?.start
                } else {
                    next = try db.statement("SELECT start FROM temp.boundary WHERE c=?").first([.number(row.channel)]) { $0.int(0) }
                }
                let (stop, kind) = ProgrammeIntervals.end(start: row.start, stop: row.end, next: next)
                let key = pair + [.number(row.channel), .number(row.start)]
                if row.start < window.lower, (stop ?? row.start) <= window.lower {
                    try db.run("DELETE FROM programme WHERE s=? AND g=? AND c=? AND start_utc=?", key)
                } else if stop != row.end {
                    try db.run("UPDATE programme SET end_utc=?,end_kind=? WHERE s=? AND g=? AND c=? AND start_utc=?",
                               [stop.map(Value.number) ?? .null, .number(Int64(kind.rawValue))] + key)
                }
                if parts {
                    var titles: [String] = []
                    try db.statement("SELECT title FROM temp.parts WHERE c=? AND start=? ORDER BY idx LIMIT 32")
                        .each([.number(row.channel), .number(row.start)]) { if let title = $0.string(0) { titles.append(title) } }
                    if titles.count > 1 {
                        try db.run("UPDATE programme SET title=? WHERE s=? AND g=? AND c=? AND start_utc=?",
                                   [.string(String(titles.joined(separator: " / ").prefix(512)))] + key)
                    }
                }
                previous = row
            }
            try checkBudget()
            try db.execute("COMMIT; BEGIN")
        }
    }
}
