import Foundation

enum GuideSchema {
    static let rules: Int64 = 2
    static func prepare(_ db: GuideDatabase) throws {
        let version = try db.scalar("PRAGMA user_version")
        guard version == 0 || version == 1 else { throw GuideIssue.incompatibleSchema }
        if version == 0 {
            try db.transaction {
                try db.execute("""
                CREATE TABLE source_state(
                    s TEXT PRIMARY KEY, active_g TEXT NOT NULL, validator TEXT,
                    rules_version INTEGER NOT NULL, retained_from INTEGER NOT NULL, retained_to INTEGER NOT NULL,
                    checked_at INTEGER NOT NULL, succeeded_at INTEGER NOT NULL,
                    coverage_from INTEGER, coverage_to INTEGER
                ) WITHOUT ROWID;
                CREATE TABLE import_run(
                    s TEXT, g TEXT, PRIMARY KEY(s,g)
                ) WITHOUT ROWID;
                CREATE TABLE guide_channel(
                    s TEXT, g TEXT, c INTEGER, xml_id TEXT NOT NULL COLLATE BINARY, conflict INTEGER NOT NULL,
                    logo_ref TEXT, PRIMARY KEY(s,g,c), UNIQUE(s,g,xml_id)
                ) WITHOUT ROWID;
                CREATE TABLE channel_alias(
                    s TEXT, g TEXT, kind INTEGER, alias TEXT, c INTEGER,
                    PRIMARY KEY(s,g,kind,alias,c)
                ) WITHOUT ROWID;
                CREATE TABLE channel_binding(
                    instance_id TEXT, room_id TEXT, s TEXT, g TEXT, origin TEXT NOT NULL, fingerprint TEXT NOT NULL,
                    c INTEGER, confidence INTEGER NOT NULL, evidence INTEGER,
                    PRIMARY KEY(instance_id,room_id,s,g)
                ) WITHOUT ROWID;
                CREATE INDEX binding_reverse ON channel_binding(s,g,c);
                CREATE TABLE source_member(
                    s TEXT, g TEXT, instance_id TEXT, revision TEXT NOT NULL,
                    PRIMARY KEY(s,g,instance_id)
                ) WITHOUT ROWID;
                CREATE TABLE programme(
                    s TEXT, g TEXT, c INTEGER, start_utc INTEGER, end_utc INTEGER, end_kind INTEGER NOT NULL,
                    title TEXT NOT NULL, subtitle TEXT, brief TEXT, icon_ref TEXT, priority INTEGER NOT NULL,
                    PRIMARY KEY(s,g,c,start_utc)
                ) WITHOUT ROWID;
                PRAGMA user_version=1;
                """)
            }
        }
        // 仅加表和索引。旧版的有效代次可直接阅读，首次重建前保留它的白名单。
        try db.transaction {
            try db.execute("""
            CREATE TABLE IF NOT EXISTS binding_revision(
                s TEXT,g TEXT,instance_id TEXT,room_id TEXT,revision TEXT,
                original_c INTEGER,confidence INTEGER,evidence INTEGER,
                PRIMARY KEY(s,g,instance_id,room_id)
            ) WITHOUT ROWID;
            CREATE INDEX IF NOT EXISTS alias_reverse ON channel_alias(s,g,c,kind,alias);
            """)
            if try db.scalar("SELECT count(*) FROM sqlite_master WHERE name='retained_channel'") == 0 {
                try db.execute("""
                CREATE TABLE retained_channel(s TEXT,g TEXT,c INTEGER, PRIMARY KEY(s,g,c)) WITHOUT ROWID;
                INSERT OR IGNORE INTO retained_channel SELECT s,g,c FROM channel_binding WHERE c IS NOT NULL;
                """)
            }
        }
        try discardUnused(db)
    }

    static func discardUnused(_ db: GuideDatabase) throws {
        var retired = [(String, String)]()
        try db.statement("""
            SELECT r.s,r.g FROM import_run AS r LEFT JOIN source_state AS a
            ON r.s=a.s AND r.g=a.active_g WHERE a.s IS NULL
            """).each([]) { row in
                retired.append((row.string(0)!, row.string(1)!))
            }
        for (key, generation) in retired {
            try discard(db, key: key, generation: generation)
        }
    }

    static func discard(_ db: GuideDatabase, key: String, generation: String) throws {
        let pair: [GuideDatabase.Value] = [.string(key), .string(generation)]
        // 动态部分仅来自固定的表名集合。逐批回收，避免一次删除钉住大 WAL。
        for table in ["programme", "channel_alias", "guide_channel", "channel_binding", "binding_revision",
                      "retained_channel", "source_member", "import_run"] {
            let columns: String
            switch table {
            case "programme": columns = "c,start_utc"
            case "channel_alias": columns = "kind,alias,c"
            case "guide_channel", "retained_channel": columns = "c"
            case "channel_binding", "binding_revision": columns = "instance_id,room_id"
            case "source_member": columns = "instance_id"
            default: columns = "g"
            }
            let sql = """
                DELETE FROM \(table) WHERE s=?1 AND g=?2 AND (\(columns)) IN
                (SELECT \(columns) FROM \(table) WHERE s=?1 AND g=?2 LIMIT 512)
                """
            repeat {
                try db.run(sql, pair)
            } while try db.scalar("SELECT changes()") > 0
        }
        try db.execute("PRAGMA wal_checkpoint(PASSIVE)")
    }
}
