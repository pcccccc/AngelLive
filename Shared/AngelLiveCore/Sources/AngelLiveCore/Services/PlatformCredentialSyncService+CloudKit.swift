import CloudKit
import Foundation

// MARK: - CloudKit 配置

private enum CloudCookieFields {
    static let containerIdentifier = "iCloud.icloud.dev.igod.simplelive"
    static let recordType = "cookie_sessions"
    static let cookieDataField = "cookie_data"
    static let platformIdField = "platform_id"
    static let updatedAtField = "updated_at"

    /// 通用 recordName 前缀
    static func sessionRecordName(for pluginId: String) -> String {
        "angellive_session_sync_\(pluginId)"
    }
}

extension PlatformCredentialSyncService {
    // MARK: - iCloud 同步 (CloudKit)

    /// 同步所有已认证平台到 CloudKit。
    /// 返回明确结果(成功 / 部分失败 / 失败),并写入 `lastSyncError` 供页面展示。
    @discardableResult
    public func syncAllToICloud() async -> OperationOutcome {
        guard PersistentSyncRetryCoordinator.shared.isPluginSyncEnabled else {
            return await syncAllToICloudDirect()
        }
        isSyncing = true
        defer { isSyncing = false }
        let sessions = await PlatformSessionManager.shared.allSessions()
        let sessionByID = Dictionary(sessions.map { ($0.pluginId, $0) }, uniquingKeysWith: { _, latest in latest })
        let pluginIDs = Set(sessionByID.keys).union(await knownCloudPluginIds())
        var revisions: [UUID] = []
        var failures: [SyncError] = []
        for pluginID in pluginIDs {
            let session = sessionByID[pluginID]
            let metadataRevision = await PlatformSessionManager.shared.metadataRevision(pluginId: pluginID)
            let version = SyncSessionVersion(
                metadataRevision: metadataRevision,
                updatedAt: session?.updatedAt,
                state: session?.state,
                isPresent: session != nil
            )
            do {
                revisions.append(try PersistentSyncRetryCoordinator.shared.enqueueCredentialUpload(
                    pluginID: pluginID,
                    version: version
                ))
            } catch {
                failures.append(SyncError.from(error))
            }
        }
        failures += await PersistentSyncRetryCoordinator.shared.runNowAndCollectFailures(revisions: revisions)
        let outcome = makeOutcome(failures: failures, total: pluginIDs.count, failedTitle: "部分平台登录信息同步失败")
        lastSyncError = outcome.error
        if outcome.isSuccess { recordICloudSyncTime() }
        return outcome
    }

    private func syncAllToICloudDirect() async -> OperationOutcome {
        isSyncing = true
        defer { isSyncing = false }

        let sessions = await collectAllPlatformSessions()
        let sessionsByPluginId: [String: SyncedCookieData] = sessions.reduce(into: [:]) { result, session in
            guard let pluginId = session.platformId else { return }
            result[pluginId] = session
        }

        let container: CKContainer
        do {
            container = try LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier)
        } catch {
            let syncError = SyncError.from(error)
            lastSyncError = syncError
            return .failure(syncError)
        }
        let database = container.privateCloudDatabase

        // 获取现有所有 cloudRecord 的 pluginId 列表
        let allPluginIds = Set(sessionsByPluginId.keys)
            .union(await knownCloudPluginIds())

        var failures: [SyncError] = []

        for pluginId in allPluginIds {
            let recordName = CloudCookieFields.sessionRecordName(for: pluginId)
            let recordID = CKRecord.ID(recordName: recordName)

            if let session = sessionsByPluginId[pluginId],
               let encoded = try? JSONEncoder().encode(session) {
                let record: CKRecord
                do {
                    record = try await database.record(for: recordID)
                } catch {
                    record = CKRecord(recordType: CloudCookieFields.recordType, recordID: recordID)
                }
                record[CloudCookieFields.cookieDataField] = encoded as NSData
                record[CloudCookieFields.platformIdField] = pluginId as NSString
                record[CloudCookieFields.updatedAtField] = Date() as NSDate
                do {
                    _ = try await database.save(record)
                } catch {
                    let syncError = SyncError.from(error)
                    failures.append(syncError)
                    Logger.warning("同步 \(pluginId) session 到 CloudKit 失败: \(syncError.displayText)", category: .general)
                }
            } else {
                // 无 session，删除云端记录
                do {
                    try await database.deleteRecord(withID: recordID)
                } catch let error as CKError where error.code == .unknownItem {
                    // 不存在则忽略
                } catch {
                    let syncError = SyncError.from(error)
                    failures.append(syncError)
                    Logger.warning("删除 CloudKit session 失败 (\(pluginId)): \(syncError.displayText)", category: .general)
                }
            }
        }

        let outcome = makeOutcome(failures: failures, total: allPluginIds.count, failedTitle: "部分平台登录信息同步失败")
        lastSyncError = outcome.error
        if outcome.isSuccess {
            recordICloudSyncTime()
            Logger.info("已同步 \(sessions.count) 个平台 session 到 CloudKit", category: .general)
        }
        return outcome
    }

    /// 从 CloudKit 同步所有平台。
    /// 返回明确结果并写入 `lastSyncError`。「记录不存在」视为正常跳过,不计入失败;
    /// 网络/权限等错误才计入。
    @discardableResult
    public func syncAllFromICloud() async -> OperationOutcome {
        guard PersistentSyncRetryCoordinator.shared.isPluginSyncEnabled else {
            return await syncAllFromICloudDirect()
        }
        isSyncing = true
        defer { isSyncing = false }
        let sessions = await PlatformSessionManager.shared.allSessions()
        let sessionByID = Dictionary(sessions.map { ($0.pluginId, $0) }, uniquingKeysWith: { _, latest in latest })
        let pluginIDs = await knownCloudPluginIds()
        var revisions: [UUID] = []
        var failures: [SyncError] = []
        for pluginID in pluginIDs {
            let session = sessionByID[pluginID]
            let metadataRevision = await PlatformSessionManager.shared.metadataRevision(pluginId: pluginID)
            let version = SyncSessionVersion(
                metadataRevision: metadataRevision,
                updatedAt: session?.updatedAt,
                state: session?.state,
                isPresent: session != nil
            )
            do {
                revisions.append(try PersistentSyncRetryCoordinator.shared.enqueueCredentialDownload(
                    pluginID: pluginID,
                    version: version
                ))
            } catch {
                failures.append(SyncError.from(error))
            }
        }
        failures += await PersistentSyncRetryCoordinator.shared.runNowAndCollectFailures(revisions: revisions)
        let outcome = makeOutcome(failures: failures, total: pluginIDs.count, failedTitle: "部分平台登录信息下载失败")
        lastSyncError = outcome.error
        if outcome.isSuccess { recordICloudSyncTime() }
        await refreshAllLoginStatus()
        return outcome
    }

    private func syncAllFromICloudDirect() async -> OperationOutcome {
        isSyncing = true
        defer { isSyncing = false }

        let container: CKContainer
        do {
            container = try LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier)
        } catch {
            let syncError = SyncError.from(error)
            lastSyncError = syncError
            return .failure(syncError)
        }
        let database = container.privateCloudDatabase

        await migrateLegacyCloudRecords(database: database)

        // 查询所有 cookie_sessions 记录
        let knownIds = await knownCloudPluginIds()
        var failures: [SyncError] = []

        for pluginId in knownIds {
            let recordName = CloudCookieFields.sessionRecordName(for: pluginId)
            let recordID = CKRecord.ID(recordName: recordName)

            do {
                let record = try await database.record(for: recordID)
                guard let data = record[CloudCookieFields.cookieDataField] as? Data,
                      let syncedData = try? JSONDecoder().decode(SyncedCookieData.self, from: data),
                      !syncedData.cookie.isEmpty else {
                    continue
                }

                // 如果本地更新，跳过
                if let local = await PlatformSessionManager.shared.getSession(pluginId: pluginId),
                   local.state == .authenticated,
                   let localCookie = local.cookie, !localCookie.isEmpty,
                   local.updatedAt >= syncedData.timestamp {
                    continue
                }

                _ = await PlatformSessionManager.shared.loginWithCookie(
                    pluginId: pluginId,
                    cookie: syncedData.cookie,
                    uid: syncedData.uid,
                    source: .iCloud,
                    validateBeforeSave: true
                )
            } catch let error as CKError where error.code == .unknownItem {
                // 该平台无云端记录，正常跳过
            } catch {
                // 网络/权限等错误,计入失败
                failures.append(SyncError.from(error))
            }
        }

        let outcome = makeOutcome(failures: failures, total: knownIds.count, failedTitle: "部分平台登录信息下载失败")
        lastSyncError = outcome.error
        if outcome.isSuccess {
            recordICloudSyncTime()
        }
        await refreshAllLoginStatus()
        return outcome
    }

    static func executePersistentUpload(
        pluginID: String,
        expectedVersion: SyncSessionVersion
    ) async throws -> PersistentSyncExecutionResult {
        let manager = PlatformSessionManager.shared
        guard await manager.metadataRevision(pluginId: pluginID) == expectedVersion.metadataRevision else {
            return .paused
        }
        let session = await manager.getSession(pluginId: pluginID)
        try Task.checkCancellation()
        guard Self.matches(session, version: expectedVersion) else { return .paused }

        let container = try LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier)
        let database = container.privateCloudDatabase
        let recordID = CKRecord.ID(recordName: CloudCookieFields.sessionRecordName(for: pluginID))
        guard let session,
              session.state == .authenticated,
              let cookie = session.cookie,
              !cookie.isEmpty else {
            do {
                try Task.checkCancellation()
                try await database.deleteRecord(withID: recordID)
            } catch let error as CKError where error.code == .unknownItem {
                return .complete
            }
            guard await manager.metadataRevision(pluginId: pluginID) == expectedVersion.metadataRevision else {
                return .paused
            }
            return .complete
        }

        let payload = SyncedCookieData(
            cookie: cookie,
            uid: session.uid,
            timestamp: session.updatedAt,
            source: .local,
            deviceName: shared.getDeviceName(),
            platformId: pluginID
        )
        let encoded = try JSONEncoder().encode(payload)
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: CloudCookieFields.recordType, recordID: recordID)
        }
        try Task.checkCancellation()
        guard await manager.metadataRevision(pluginId: pluginID) == expectedVersion.metadataRevision else {
            return .paused
        }
        try Task.checkCancellation()
        record[CloudCookieFields.cookieDataField] = encoded as NSData
        record[CloudCookieFields.platformIdField] = pluginID as NSString
        record[CloudCookieFields.updatedAtField] = session.updatedAt as NSDate
        _ = try await database.save(record)
        try Task.checkCancellation()
        guard await manager.metadataRevision(pluginId: pluginID) == expectedVersion.metadataRevision else {
            return .paused
        }
        return .complete
    }

    static func executePersistentDownload(
        pluginID: String,
        expectedVersion: SyncSessionVersion
    ) async throws -> PersistentSyncExecutionResult {
        let manager = PlatformSessionManager.shared
        guard await manager.metadataRevision(pluginId: pluginID) == expectedVersion.metadataRevision else {
            return .paused
        }
        let current = await manager.getSession(pluginId: pluginID)
        guard matches(current, version: expectedVersion) else { return .paused }
        let container = try LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier)
        let database = container.privateCloudDatabase
        let recordID = CKRecord.ID(recordName: CloudCookieFields.sessionRecordName(for: pluginID))
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            return .complete
        }
        try Task.checkCancellation()
        guard let data = record[CloudCookieFields.cookieDataField] as? Data,
              let synced = try? JSONDecoder().decode(SyncedCookieData.self, from: data),
              !synced.cookie.isEmpty else {
            return .complete
        }
        if let current, current.state == .authenticated, current.updatedAt >= synced.timestamp {
            return .complete
        }
        let result = await manager.loginWithCookieIfUnchanged(
            pluginId: pluginID,
            cookie: synced.cookie,
            uid: synced.uid,
            source: .iCloud,
            expectedMetadataRevision: expectedVersion.metadataRevision
        )
        switch result {
        case .stale:
            return .paused
        case .completed(let validation):
            switch validation {
            case .valid:
                return .complete
            case .expired:
                throw SyncError(code: -201, kind: .unknown, title: "云端登录已过期", advice: "请重新登录后再同步。", rawDescription: "expired")
            case .invalid(let reason):
                throw SyncError(code: -202, kind: .unknown, title: "云端登录无效", advice: "请重新登录后再同步。", rawDescription: reason)
            case .networkError(let message):
                throw SyncError(code: -203, kind: .networkBlocked, title: "登录信息校验失败", advice: "请检查网络后重试。", rawDescription: message)
            }
        }
    }

    private static func matches(_ session: PlatformSession?, version: SyncSessionVersion) -> Bool {
        guard version.isPresent else { return session == nil }
        guard let session else { return false }
        return session.updatedAt == version.updatedAt && session.state == version.state
    }

    /// 把一批失败聚合成 OperationOutcome:无失败→success;全失败→failure;部分→partial。
    private func makeOutcome(failures: [SyncError], total: Int, failedTitle: String) -> OperationOutcome {
        guard let representative = failures.first else { return .success }
        if failures.count >= total {
            return .failure(representative)
        }
        let partial = SyncError(
            code: representative.code,
            kind: .partialFailure(failed: failures.count, total: total),
            title: failedTitle,
            advice: representative.advice ?? "请稍后重试。",
            rawDescription: representative.rawDescription
        )
        return .partial(partial)
    }

    /// 云端同步预览（时间 + 平台列表），不下载 Cookie
    public struct ICloudSyncPreview: Sendable {
        public let latestTime: Date?
        public let platformNames: [String]
    }

    public func fetchCloudSyncPreview() async -> ICloudSyncPreview {
        guard let container = try? LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier) else {
            return ICloudSyncPreview(latestTime: nil, platformNames: [])
        }
        let database = container.privateCloudDatabase

        var latestDate: Date?
        var platformNames: [String] = []
        let names = SessionPlatformNames()

        let knownIds = await knownCloudPluginIds()
        for pluginId in knownIds {
            let recordName = CloudCookieFields.sessionRecordName(for: pluginId)
            let recordID = CKRecord.ID(recordName: recordName)
            if let record = try? await database.record(for: recordID),
               let data = record[CloudCookieFields.cookieDataField] as? Data,
               let syncedData = try? JSONDecoder().decode(SyncedCookieData.self, from: data),
               !syncedData.cookie.isEmpty {
                if let date = record[CloudCookieFields.updatedAtField] as? Date {
                    if latestDate == nil || date > latestDate! {
                        latestDate = date
                    }
                }
                platformNames.append(names.displayName(for: pluginId))
            }
        }

        return ICloudSyncPreview(latestTime: latestDate, platformNames: platformNames)
    }

    /// 清理 CloudKit 中保存的所有平台登录信息，不影响本地登录态。
    @discardableResult
    public func clearAllICloudSessions() async -> Int {
        isSyncing = true
        defer { isSyncing = false }

        guard let container = try? LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier) else {
            return 0
        }
        let database = container.privateCloudDatabase
        var recordIDsByName: [String: CKRecord.ID] = [:]

        let query = CKQuery(recordType: CloudCookieFields.recordType, predicate: NSPredicate(value: true))
        do {
            let records = try await database.records(matching: query, resultsLimit: 99999)
            for record in records.matchResults.compactMap({ try? $0.1.get() }) {
                recordIDsByName[record.recordID.recordName] = record.recordID
            }
        } catch {
            Logger.warning("查询 CloudKit session 记录失败: \(error.localizedDescription)", category: .general)
        }

        for pluginId in await knownCloudPluginIds() {
            let recordName = CloudCookieFields.sessionRecordName(for: pluginId)
            recordIDsByName[recordName] = CKRecord.ID(recordName: recordName)
        }
        for recordName in legacyCloudRecordNames() {
            recordIDsByName[recordName] = CKRecord.ID(recordName: recordName)
        }

        var deletedCount = 0
        for recordID in recordIDsByName.values {
            do {
                try await database.deleteRecord(withID: recordID)
                deletedCount += 1
            } catch let error as CKError where error.code == .unknownItem {
                // 记录本就不存在，忽略。
            } catch {
                Logger.warning("清理 CloudKit session 失败 (\(recordID.recordName)): \(error.localizedDescription)", category: .general)
            }
        }

        recordICloudSyncTime()
        Logger.info("已清理 \(deletedCount) 个 CloudKit 平台 session", category: .general)
        return deletedCount
    }

    /// 清除指定平台登录态
    public func clearSession(pluginId: String, clearICloud: Bool = true) async {
        await PlatformSessionManager.shared.clearSession(pluginId: pluginId)
        loggedInByPluginId[pluginId] = false

        if clearICloud {
            guard let container = try? LivePersistentSyncRetryExecutor.cloudContainer(identifier: CloudCookieFields.containerIdentifier) else {
                return
            }
            let database = container.privateCloudDatabase
            let recordName = CloudCookieFields.sessionRecordName(for: pluginId)
            let recordID = CKRecord.ID(recordName: recordName)
            do {
                try await database.deleteRecord(withID: recordID)
            } catch let error as CKError where error.code == .unknownItem {
                // 不存在则忽略
            } catch {
                Logger.warning("清除 CloudKit session 失败 (\(pluginId)): \(error.localizedDescription)", category: .general)
            }
        }
    }

    /// 清除所有平台登录态
    public func clearAllSessions(clearICloud: Bool = true) async {
        let sessions = await PlatformSessionManager.shared.allSessions()
        for session in sessions {
            await clearSession(pluginId: session.pluginId, clearICloud: clearICloud)
        }
    }

    /// 获取已知的云端 pluginId 列表（基于本地已知 session + 已安装插件）
    private func knownCloudPluginIds() async -> Set<String> {
        var ids = Set<String>()

        // 本地所有 session
        let sessions = await PlatformSessionManager.shared.allSessions()
        for session in sessions {
            ids.insert(session.pluginId)
        }

        // 已安装插件
        let installed = SandboxPluginCatalog.installedPluginIds()
        for id in installed {
            ids.insert(id)
        }

        return ids
    }

    // MARK: - 旧数据迁移

    private func migrateLegacyCloudRecords(database: CKDatabase) async {
        for platform in LiveParseJSPlatformManager.availablePlatforms {
            guard let recordNames = platform.sessionMigration?.legacyCloudRecordNames else { continue }
            for recordName in recordNames {
                await migrateLegacyCloudRecord(
                    database: database,
                    legacyRecordName: recordName,
                    pluginId: platform.pluginId
                )
            }
        }
    }

    private func migrateLegacyCloudRecord(database: CKDatabase, legacyRecordName: String, pluginId: String) async {
        let legacyRecordID = CKRecord.ID(recordName: legacyRecordName)
        let newRecordName = CloudCookieFields.sessionRecordName(for: pluginId)
        let newRecordID = CKRecord.ID(recordName: newRecordName)

        do {
            let legacyRecord = try await database.record(for: legacyRecordID)
            guard let data = legacyRecord[CloudCookieFields.cookieDataField] as? Data else { return }

            // 如果新 record 已存在且更新，跳过
            if let newRecord = try? await database.record(for: newRecordID),
               let newDate = newRecord[CloudCookieFields.updatedAtField] as? Date,
               let oldDate = legacyRecord[CloudCookieFields.updatedAtField] as? Date,
               newDate >= oldDate {
                // 新记录���新，删除旧记录即可
            } else {
                // 复制到新 record
                let newRecord = CKRecord(recordType: CloudCookieFields.recordType, recordID: newRecordID)
                newRecord[CloudCookieFields.cookieDataField] = data as NSData
                newRecord[CloudCookieFields.platformIdField] = pluginId as NSString
                newRecord[CloudCookieFields.updatedAtField] = legacyRecord[CloudCookieFields.updatedAtField]
                _ = try await database.save(newRecord)
            }

            // 删除旧记录
            try await database.deleteRecord(withID: legacyRecordID)
            Logger.info("已迁移旧 CloudKit 记录到新命名", category: .general)
        } catch let error as CKError where error.code == .unknownItem {
            // 旧记录不存在，无需迁移
        } catch {
            Logger.warning("迁移旧 CloudKit 记录失败: \(error.localizedDescription)", category: .general)
        }
    }

    private func legacyCloudRecordNames() -> [String] {
        LiveParseJSPlatformManager.availablePlatforms
            .compactMap { $0.sessionMigration?.legacyCloudRecordNames }
            .flatMap { $0 }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
