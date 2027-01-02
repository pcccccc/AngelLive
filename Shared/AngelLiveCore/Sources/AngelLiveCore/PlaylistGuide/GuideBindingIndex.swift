import Foundation

/// 只有索引写者调用。切换人工选择时一起保存原来的自动结果、修订号和展示映射。
enum GuideBindingIndex {
    typealias Value = GuideDatabase.Value

    static func reconcile(_ db: GuideDatabase, source: GuideSource, generation: String) throws -> Set<String> {
        let pair: [Value] = [.string(source.key), .string(generation)]
        var missing: Set<String> = []
        for (id, member) in source.members {
            let base = pair + [.string(id.uuidString)]
            var previous: [String: String] = [:]
            try db.statement("SELECT room_id,revision FROM binding_revision WHERE s=? AND g=? AND instance_id=?")
                .each(base) { row in previous[row.string(0)!] = row.string(1) }
            for room in Set(previous.keys).union(member.overrides.keys) {
                try Task.checkCancellation()
                let values = base + [.string(room)]
                let entry = member.overrides[room]
                let stamp = entry.map { $0.revision.uuidString + ($0.stale ? "-stale" : "") }
                guard previous[room] != stamp else { continue }
                if previous[room] != nil {
                    try db.run("""
                        UPDATE channel_binding SET (c,confidence,evidence)=(
                          SELECT original_c,confidence,evidence FROM binding_revision
                          WHERE s=?1 AND g=?2 AND instance_id=?3 AND room_id=?4)
                        WHERE s=?1 AND g=?2 AND instance_id=?3 AND room_id=?4
                        """, values)
                    try db.run("DELETE FROM binding_revision WHERE s=? AND g=? AND instance_id=? AND room_id=?", values)
                }
                guard let entry, let stamp else { continue }
                try db.run("""
                    INSERT INTO binding_revision
                    SELECT s,g,instance_id,room_id,?5,c,confidence,evidence FROM channel_binding
                    WHERE s=?1 AND g=?2 AND instance_id=?3 AND room_id=?4
                    """, values + [.string(stamp)])
                if entry.choice == .automatic && !entry.stale { continue }
                var c: Int64?
                var grade = GuideMatch.unmatched
                if !entry.stale, case .manual(let key, let xmlID) = entry.choice, key == source.key {
                    let found = try db.scalar("""
                        SELECT CASE WHEN conflict=1 THEN -1 ELSE c END FROM guide_channel
                        WHERE s=? AND g=? AND xml_id=?
                        """, pair + [.string(xmlID)])
                    if found > 0 {
                        c = found
                        grade = .exactID
                        if try db.scalar("SELECT 1 FROM retained_channel WHERE s=? AND g=? AND c=?",
                                         pair + [.number(found)]) == 0 {
                            missing.insert(room)
                        }
                    } else if found < 0 {
                        grade = .ambiguous
                    } else {
                        // 搜索结果提交前可能已换代。仅显式编辑触发一次补建。
                        missing.insert(room)
                    }
                }
                try db.run("""
                    UPDATE channel_binding SET c=?5,confidence=?6,evidence=NULL
                    WHERE s=?1 AND g=?2 AND instance_id=?3 AND room_id=?4
                    """, values + [c.map(Value.number) ?? .null, .number(Int64(grade.rawValue))])
            }
        }
        return missing
    }
}
