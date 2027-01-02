import Foundation

enum GuideQueries {
    static let fields = "start_utc,end_utc,end_kind,title,subtitle,brief,icon_ref"
    static let prefix = "SELECT \(fields) FROM programme WHERE s=?1 AND g=?2 AND c=?3 AND "
    // 可见卡片只读取轻量字段。详情和长文本留给日程查询。
    static let headline = "SELECT start_utc,end_utc,end_kind,title,NULL,NULL,icon_ref " +
        "FROM programme WHERE s=?1 AND g=?2 AND c=?3 AND "
    static let current = headline + "start_utc<=?4 ORDER BY start_utc DESC LIMIT 1"
    static let next = headline + "start_utc>?4 ORDER BY start_utc LIMIT 1"
    static let prior = prefix + "start_utc<?4 ORDER BY start_utc DESC LIMIT 1"
    static let day = prefix + "start_utc>=?4 AND start_utc<?5 ORDER BY start_utc LIMIT ?6"

    static func programme(_ row: GuideDatabase.Statement) -> GuideProgramme {
        .init(startUTC: row.int(0), endUTC: row.optionalInt(1),
              endKind: ProgrammeEnd(rawValue: Int(row.int(2))) ?? .unknown,
              title: row.string(3) ?? "", subtitle: row.string(4), brief: row.string(5), iconReference: row.string(6))
    }
}

private struct GuideBinding {
    let source: GuideSource
    let priority: Int
    let generation: String
    let c: Int64?
    let match: GuideMatch
    let xmlID: String?
    let logo: String?
    let checked: Int64
    var diagnostics: BindingDiagnostics
    let revision: String?

    var values: [GuideDatabase.Value] {
        [.string(source.key), .string(generation), c.map(GuideDatabase.Value.number) ?? .null]
    }
}

/// 各 actor 独占只读连接，一个可见批次共享预编译语句和一个 WAL 读快照。
actor GuideReader {
    typealias Value = GuideDatabase.Value
    private let file: URL
    private var connection: GuideDatabase?
    init(directory: URL) { file = directory.appendingPathComponent("guide.sqlite") }

    func close() { connection = nil }

    func database() throws -> GuideDatabase? {
        guard FileManager.default.fileExists(atPath: file.path) else { connection = nil; return nil }
        if let connection { return connection }
        let db = try GuideDatabase(file, readOnly: true)
        guard try db.scalar("PRAGMA user_version") == 1 else { return nil }
        connection = db
        return db
    }

    private func binding(_ db: GuideDatabase, key: ChannelKey, sources: [GuideSource]) throws -> GuideBinding? {
        var best: GuideBinding?
        var nameMatches = Set<String>()
        let lookup = try db.statement("""
            SELECT a.active_g,b.c,b.confidence,d.xml_id,d.logo_ref,a.checked_at,b.fingerprint,v.revision,r.c
            FROM source_state a JOIN channel_binding b ON b.s=a.s AND b.g=a.active_g
            LEFT JOIN guide_channel d ON d.s=b.s AND d.g=b.g AND d.c=b.c
            LEFT JOIN binding_revision v ON v.s=b.s AND v.g=b.g AND v.instance_id=b.instance_id AND v.room_id=b.room_id
            LEFT JOIN retained_channel r ON r.s=b.s AND r.g=b.g AND r.c=b.c
            WHERE b.instance_id=?1 AND b.room_id=?2 AND a.s=?3 AND b.origin=?4
            """)
        for source in sources {
            guard key.scope == source.privacy.scope, let member = source.members[key.instanceID],
                  let fingerprint = member.fingerprints[key.roomID] else { continue }
            let values: [Value] = [.string(key.instanceID.uuidString), .string(key.roomID),
                                   .string(source.key), .string(member.catalog.sourceRevision)]
            try lookup.each(values) { row in
                guard let generation = row.string(0), let grade = GuideMatch(rawValue: Int(row.int(2))),
                      row.string(6) == fingerprint else { return }
                let entry = member.overrides[key.roomID]
                let choice = entry?.choice ?? .automatic
                let stamp = entry.map { $0.revision.uuidString + ($0.stale ? "-stale" : "") }
                guard row.string(7) == stamp else { return }
                let reason: BindingReason
                if entry?.stale == true {
                    reason = .needsRebind
                } else {
                    switch choice {
                    case .automatic:
                        reason = [.exactID, .normalizedID, .name, .qualitySuffix, .ambiguous, .unmatched][grade.rawValue - 1]
                    case .unbound: reason = .unbound
                    case .manual(let target, let identifier):
                        if source.key != target {
                            if sources.contains(where: { $0.key == target && $0.members[key.instanceID] != nil }) { return }
                            reason = .needsRebind
                        } else if row.string(3) != identifier {
                            reason = .needsRebind
                        } else {
                            reason = row.optionalInt(8) == nil ? .pendingImport : .manual
                        }
                    }
                }
                if choice == .automatic, grade == .name || grade == .qualitySuffix {
                    nameMatches.insert(source.key)
                }
                if let best, (best.match.rawValue, best.priority) <= (grade.rawValue, member.priority) { return }
                let diagnostic = BindingDiagnostics(choice: choice, confidence: grade, reason: reason,
                    matchedSourceKey: grade.isBound ? source.key : nil, matchedXMLChannelID: row.string(3))
                best = GuideBinding(source: source, priority: member.priority, generation: generation,
                                    c: row.optionalInt(1), match: grade, xmlID: row.string(3),
                                    logo: row.string(4), checked: row.int(5), diagnostics: diagnostic, revision: stamp)
            }
        }
        // 保留原有来源优先级和时间轴，只对多来源同名自动命中提示人工确认。
        if var winner = best, nameMatches.count > 1, nameMatches.contains(winner.source.key) {
            winner.diagnostics = .init(choice: .automatic, confidence: winner.match, reason: .ambiguous,
                                       matchedSourceKey: winner.source.key, matchedXMLChannelID: winner.xmlID)
            return winner
        }
        return best
    }

    func nowNext(_ keys: [ChannelKey], date: Date, sources: [GuideSource], failed: Set<String>) throws
        -> [ChannelKey: GuideNowNext] {
        guard !keys.isEmpty, !sources.isEmpty, let db = try database() else { return [:] }
        let time = Int64(date.timeIntervalSince1970.rounded(.down))
        return try db.transaction {
            let current = try db.statement(GuideQueries.current)
            let next = try db.statement(GuideQueries.next)
            var results: [ChannelKey: GuideNowNext] = [:]
            for key in keys {
                try Task.checkCancellation()
                guard let b = try binding(db, key: key, sources: sources) else { continue }
                let args = b.values + [.number(time)]
                let prior = try current.first(args, GuideQueries.programme)
                let active = prior.flatMap { ($0.endUTC ?? $0.startUTC) > time ? $0 : nil }
                let upcoming = try next.first(args, GuideQueries.programme)
                let stale = b.source.interval.map { Double(time - b.checked) >= $0 } ?? false
                results[key] = GuideNowNext(key: key, sourceKey: b.source.key, generation: b.generation,
                                           match: b.match, xmlChannelID: b.xmlID, logoReference: b.logo,
                                           current: active, next: upcoming,
                                           stale: stale || failed.contains(b.source.key) || b.diagnostics.needsRebind,
                                           binding: b.diagnostics, bindingRevision: b.revision)
            }
            return results
        }
    }

    func currentLogo(for value: GuideNowNext, sources: [GuideSource], allowExternalHost: Bool) throws -> URL? {
        guard let reference = value.logoReference, let db = try database() else { return nil }
        return try db.transaction {
            guard let b = try binding(db, key: value.key, sources: sources),
                  b.source.key == value.sourceKey, b.generation == value.generation,
                  b.revision == value.bindingRevision, b.logo == reference, b.match.isBound else { return nil }
            let plain = try b.source.privacy.open(reference, context: b.source.key + b.generation)
            guard let url = PlaylistGuideCandidate.normalized(plain),
                  allowExternalHost || (url.host == b.source.url.host && url.scheme == b.source.url.scheme
                                      && url.port == b.source.url.port) else { return nil }
            return url
        }
    }

    func schedule(_ key: ChannelKey, interval: DateInterval, cursor: GuideCursor?,
                  sources: [GuideSource], pageSize: Int = 100) throws -> GuideSchedule {
        let empty = GuideSchedule(sourceKey: nil, generation: nil, xmlChannelID: nil, programmes: [], cursor: nil)
        guard interval.duration > 0, let db = try database() else { return empty }
        return try db.transaction {
            guard let b = try binding(db, key: key, sources: sources), b.c != nil else { return empty }
            if let cursor {
                guard cursor.key == key, cursor.interval == interval, cursor.source == b.source.key,
                      cursor.generation == b.generation, cursor.bindingRevision == b.revision else { throw GuideIssue.obsolete }
            }
            let first = Int64(ceil(interval.start.timeIntervalSince1970))
            let last = Int64(ceil(interval.end.timeIntervalSince1970))
            let start = cursor.map { $0.after + 1 } ?? first
            var result: [GuideProgramme] = []
            if cursor == nil, let prior = try db.statement(GuideQueries.prior)
                .first(b.values + [.number(first)], GuideQueries.programme),
               let end = prior.endUTC, Double(end) > interval.start.timeIntervalSince1970 {
                result.append(prior)
            }
            let args = b.values + [.number(start), .number(last), .number(Int64(pageSize + 1))]
            try db.statement(GuideQueries.day).each(args) { result.append(GuideQueries.programme($0)) }
            var next: GuideCursor?
            if result.count > pageSize {
                result.removeSubrange(pageSize...)
                next = GuideCursor(key: key, interval: interval, source: b.source.key,
                                   generation: b.generation, after: result[pageSize - 1].startUTC,
                                   bindingRevision: b.revision)
            }
            return GuideSchedule(sourceKey: b.source.key, generation: b.generation,
                                 xmlChannelID: b.xmlID, programmes: result, cursor: next)
        }
    }

    func status(instanceID: UUID, sources: [GuideSource]) throws -> [GuideSourceStatus] {
        try summary(instanceID: instanceID, sources: sources).sources
    }

    /// 来源按优先级排列。与批读一致，匹配级别优先、同级取首个来源。
    func summary(instanceID: UUID, sources: [GuideSource]) throws -> GuideSummary {
        guard let db = try database() else { return try collect(nil, instanceID, sources) }
        return try db.transaction { try collect(db, instanceID, sources) }
    }

    private func collect(_ db: GuideDatabase?, _ instanceID: UUID, _ sources: [GuideSource]) throws -> GuideSummary {
        struct Binding: Hashable {
            let source: String
            let channel: Int64
        }
        var summary = GuideSummary()
        var best: [String: (grade: Int64, binding: Binding)] = [:]
        var counts: [Binding: Int] = [:]
        for source in sources {
            guard let member = source.members[instanceID] else { continue }
            var status = GuideSourceStatus(sourceKey: source.key,
                                           reference: PlaylistGuideCandidate.digest(source.url.absoluteString),
                                           host: source.url.host ?? "",
                                           shared: source.members.count > 1, channelCount: member.catalog.channels.count)
            if let db {
                let args: [Value] = [.string(source.key), .string(instanceID.uuidString),
                                     .string(member.catalog.sourceRevision)]
                var channels = Set<Int64>()
                try db.statement("""
                    SELECT a.checked_at,a.succeeded_at,a.active_g,b.room_id,b.c,b.confidence,b.fingerprint
                    FROM source_state a LEFT JOIN channel_binding b ON b.s=a.s AND b.g=a.active_g
                    AND b.instance_id=?2 AND b.origin=?3 WHERE a.s=?1
                    """).each(args) { row in
                        status.checkedAt = Date(timeIntervalSince1970: Double(row.int(0)))
                        status.succeededAt = Date(timeIntervalSince1970: Double(row.int(1)))
                        status.phase = .ready
                        guard let room = row.string(3), member.fingerprints[room] == row.string(6) else { return }
                        if let c = row.optionalInt(4), let g = row.string(2) {
                            status.matched += 1
                            if channels.insert(c).inserted {
                                let count = Int(try db.scalar(
                                    "SELECT count(*) FROM programme WHERE s=? AND g=? AND c=?",
                                    [.string(source.key), .string(g), .number(c)]
                                ))
                                counts[Binding(source: source.key, channel: c)] = count
                                status.programmeCount += count
                            }
                            if row.int(5) < (best[room]?.grade ?? .max) {
                                best[room] = (row.int(5), Binding(source: source.key, channel: c))
                            }
                        } else if row.int(5) == GuideMatch.ambiguous.rawValue { status.ambiguous += 1 }
                    }
            }
            summary.sources.append(status)
        }
        summary.matched = best.count
        summary.programmes = Set(best.values.map { $0.binding }).reduce(0) { $0 + (counts[$1] ?? 0) }
        return summary
    }
}
