import Foundation

public struct GuideChannelResult: Sendable, Equatable {
    public let xmlChannelID: String
    public let displayName: String
    public let logoRef: String?
    public let current: GuideProgramme?
    public let next: GuideProgramme?
    public let isAmbiguous: Bool
}

public struct GuideChannelCursor: Sendable, Equatable {
    let instanceID: UUID
    let sourceKey: String
    let generation: String
    let query: String
    let phase: Int
    let alias: String
    let c: Int64
}

public struct GuideChannelPage: Sendable {
    public let channels: [GuideChannelResult]
    public let cursor: GuideChannelCursor?
    /// 空查询的第一页随同一个只读事务返回当前代次的频道总数。
    public let total: Int?
}

extension GuideQueries {
    // 先按 ID 和名称精确查，再按 ID 和名称前缀查，反向索引只检查候选自身的别名。
    // UTF-8 二进制序中 FF 大于任一合法后续字节，包含以最大 Unicode 标量结尾的前缀。
    static func channels(exact: Bool) -> String {
        let range = exact ? "a.alias=?4" : "a.alias>?4 AND a.alias<CAST(?4 || x'ff' AS TEXT)"
        return """
            SELECT a.alias,a.c,d.xml_id,d.logo_ref,d.conflict,
              (SELECT alias FROM channel_alias n WHERE n.s=a.s AND n.g=a.g AND n.c=a.c AND n.kind=-1 LIMIT 1)
            FROM channel_alias a CROSS JOIN guide_channel d USING(s,g,c)
            WHERE a.s=?1 AND a.g=?2 AND a.kind=?3 AND \(range)
            AND (a.alias,a.c)>(?5,?6)
            AND NOT EXISTS (
                SELECT 1 FROM channel_alias b WHERE b.s=a.s AND b.g=a.g AND b.c=a.c AND b.kind IN (1,2)
                AND b.alias>=?4 AND b.alias<CAST(?4 || x'ff' AS TEXT)
                AND (b.alias<>?4,b.kind,b.alias)<(a.alias<>?4,a.kind,a.alias)
            )
            ORDER BY a.alias,a.c LIMIT ?7
            """
    }
}

extension GuideReader {
    func search(instanceID: UUID, source: GuideSource, query: String, limit: Int,
                cursor: GuideChannelCursor?, date: Date) throws -> GuideChannelPage {
        let term = GuideNameNormalizer.name(query)
        let size = min(100, max(1, limit))
        guard term.utf8.count <= 512 else { throw GuideIssue.limit }
        guard let db = try database() else { return .init(channels: [], cursor: nil, total: 0) }
        return try db.transaction {
            guard let g = try db.statement("SELECT active_g FROM source_state WHERE s=?")
                .first([.string(source.key)], { $0.string(0)! }) else { return .init(channels: [], cursor: nil, total: 0) }
            if let cursor {
                guard cursor.sourceKey == source.key, cursor.generation == g, cursor.instanceID == instanceID,
                      cursor.query == term else { throw GuideIssue.obsolete }
            }
            let pair: [Value] = [.string(source.key), .string(g)]
            var count: Int?
            if cursor == nil && term.isEmpty {
                count = try db.statement("SELECT count(*) FROM guide_channel WHERE s=? AND g=?")
                    .first(pair, { Int($0.int(0)) })
            }
            var results: [GuideChannelResult] = []
            var last: GuideChannelCursor?
            let time = Int64(date.timeIntervalSince1970.rounded(.down))
            for phase in (cursor?.phase ?? 0)..<4 {
                let after = cursor?.phase == phase ? cursor : nil
                let args: [Value] = pair + [.number(Int64(1 + phase % 2)), .string(term),
                                            .string(after?.alias ?? term), .number(after?.c ?? 0),
                                            .number(Int64(size + 1 - results.count))]
                try db.statement(GuideQueries.channels(exact: phase < 2)).each(args) { row in
                    try Task.checkCancellation()
                    let c = row.int(1)
                    let values: [Value] = pair + [.number(c), .number(time)]
                    let prior = try db.statement(GuideQueries.current).first(values, GuideQueries.programme)
                    let current = prior.flatMap { ($0.endUTC ?? $0.startUTC) > time ? $0 : nil }
                    let next = try db.statement(GuideQueries.next).first(values, GuideQueries.programme)
                    let id = row.string(2)!
                    results.append(.init(xmlChannelID: id, displayName: row.string(5) ?? id,
                                         logoRef: row.string(3), current: current, next: next, isAmbiguous: row.int(4) == 1))
                    if results.count == size {
                        last = .init(instanceID: instanceID, sourceKey: source.key, generation: g, query: term,
                                     phase: phase, alias: row.string(0)!, c: c)
                    }
                }
                if results.count > size {
                    results.removeLast()
                    return .init(channels: results, cursor: last, total: count)
                }
            }
            return .init(channels: results, cursor: nil, total: count)
        }
    }
}
