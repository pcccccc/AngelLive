//
//  PlatformCredentialSyncService.swift
//  AngelLiveCore
//
//  通用凭证同步服务：iCloud (CloudKit) + Bonjour 局域网同步。
//  全部平台统一走 PlatformSessionManager。
//

import Foundation
import CryptoKit
import Network
import CloudKit
#if canImport(UIKit)
import UIKit
#endif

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

// MARK: - Cookie 同步数据模型

/// Cookie 同步来源
public enum CookieSyncSource: String, Codable, Sendable {
    case local = "local"
    case iCloud = "icloud"
    case bonjour = "bonjour"
    case manual = "manual"
}

/// 同步的 Cookie 数据
public struct SyncedCookieData: Codable, Sendable {
    public let cookie: String
    public let uid: String?
    public let timestamp: Date
    public let source: CookieSyncSource
    public let deviceName: String?
    public let platformId: String?

    public init(cookie: String, uid: String?, timestamp: Date = Date(), source: CookieSyncSource, deviceName: String? = nil, platformId: String? = nil) {
        self.cookie = cookie
        self.uid = uid
        self.timestamp = timestamp
        self.source = source
        self.deviceName = deviceName
        self.platformId = platformId
    }
}

/// 多平台同步载荷
public struct MultiPlatformSyncPayload: Codable, Sendable {
    public let sessions: [SyncedCookieData]
    public let deviceName: String?
    public let timestamp: Date

    public init(sessions: [SyncedCookieData], deviceName: String? = nil) {
        self.sessions = sessions
        self.deviceName = deviceName
        self.timestamp = Date()
    }
}

struct BonjourPayloadBuffer: Sendable {
    static let maximumSize = 1_048_576

    enum BufferError: Error {
        case payloadTooLarge
    }

    private var bytes = Data()
    private let limit: Int

    init(limit: Int = Self.maximumSize) {
        self.limit = limit
    }

    mutating func append(_ chunk: Data?, isComplete: Bool) throws -> Data? {
        if let chunk {
            guard chunk.count <= limit - bytes.count else {
                throw BufferError.payloadTooLarge
            }
            bytes.append(chunk)
        }
        return isComplete ? bytes : nil
    }
}

// MARK: - Bonjour pairing

enum BonjourCredentialPairing {
    enum Role: UInt8 {
        case sender, receiver

        var peer: Self { self == .sender ? .receiver : .sender }
    }

    enum PairingError: Error { case authentication, invalidFrame }

    static func newCode(excluding previous: String? = nil) -> String {
        var code: String
        repeat {
            // Int.random uses SystemRandomNumberGenerator and unbiased range sampling.
            code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        } while code == previous
        return code
    }

    // One authenticated message per connection. Separate keys for credentials and the receipt.
    @MainActor
    final class Channel {
        private var payloadKey: SymmetricKey?
        private let receiptKey: SymmetricKey

        fileprivate init(payloadKey: SymmetricKey, receiptKey: SymmetricKey) {
            self.payloadKey = payloadKey
            self.receiptKey = receiptKey
        }

        private func takeKey() throws -> SymmetricKey {
            guard let key = payloadKey else { throw PairingError.authentication }
            payloadKey = nil
            return key
        }

        func seal(_ plaintext: Data) throws -> Data {
            guard let sealed = try AES.GCM.seal(plaintext, using: takeKey()).combined else {
                throw PairingError.invalidFrame
            }
            return sealed
        }

        func open(_ ciphertext: Data) throws -> Data {
            let key = try takeKey()
            return try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: key)
        }

        func receipt(for ciphertext: Data) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: ciphertext, using: receiptKey))
        }

        func verifyReceipt(_ receipt: Data, for ciphertext: Data) -> Bool {
            HMAC<SHA256>.isValidAuthenticationCode(receipt, authenticating: ciphertext, using: receiptKey)
        }
    }

    // EC-SPEKE: the full passcode selects a P-256 point whose discrete logarithm is
    // unknown. Hashing the code to a *private scalar* and multiplying the standard
    // generator would reveal the relation between generators and is not equivalent.
    struct Passkey {
        fileprivate let generator: P256.KeyAgreement.PublicKey

        init(code: String) throws {
            guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw PairingError.authentication
            }
            // Construct the local code's point before opening the socket or displaying the
            // code. The peer supplies no input to point selection. Always try the same
            // number of compressed encodings; choose the first valid x with even y.
            let seed = Data(("AngelLive/credential-pairing/SPEKE-P256/v1/" + code).utf8)
            var selected: P256.KeyAgreement.PublicKey?
            for counter in UInt8(0)..<64 {
                let x = SHA256.hash(data: seed + [counter])
                let candidate = try? P256.KeyAgreement.PublicKey(compressedRepresentation: Data([2]) + x)
                if selected == nil { selected = candidate }
            }
            guard let selected else { throw PairingError.authentication }
            generator = selected
        }
    }

    @MainActor
    static func authenticate(
        role: Role, passkey: Passkey,
        send: (Data) async throws -> Void,
        receive: (Int) async throws -> Data
    ) async throws -> Channel {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        // CryptoKit ECDH returns the x-coordinate of scalar × point. Either sign
        // of a received share gives the same final x-coordinate on this prime-order curve.
        let share = try ephemeral.sharedSecretFromKeyAgreement(with: passkey.generator).withUnsafeBytes { Data($0) }
        let version = Data("ALCP1".utf8)
        try await send(version + share)
        let hello = try await receive(version.count + 32)
        guard hello.count == version.count + 32, hello.starts(with: version) else {
            throw PairingError.invalidFrame
        }
        let peerShare = Data(hello.suffix(32))
        guard peerShare != share else { throw PairingError.authentication }
        let peer = try P256.KeyAgreement.PublicKey(compressedRepresentation: Data([2]) + peerShare)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: peer)
        // Bind both shares in role order. Confirmation, payload and receipt keys are
        // independent. A peer gets one all-or-nothing check of the entire passcode.
        let transcript = version + (role == .sender ? share + peerShare : peerShare + share)
        func key(for purpose: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript,
                sharedInfo: Data(purpose.utf8), outputByteCount: 32)
        }
        let confirmationKey = key(for: "confirmation")
        let proof = HMAC<SHA256>.authenticationCode(for: Data([role.rawValue]), using: confirmationKey)
        try await send(Data(proof))
        let peerProof = try await receive(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(
            peerProof, authenticating: Data([role.peer.rawValue]), using: confirmationKey
        ) else { throw PairingError.authentication }
        return Channel(payloadKey: key(for: "payload"), receiptKey: key(for: "receipt"))
    }
}

// MARK: - 凭证同步服务

@MainActor
public final class PlatformCredentialSyncService: ObservableObject {
    public static let shared = PlatformCredentialSyncService()

    // MARK: - Published Properties

    @Published public var isSyncing = false
    /// 最近一次 iCloud 同步的错误(成功后置 nil),供页面展示「原因 + 错误码」。
    @Published public var lastSyncError: SyncError?
    @Published public var iCloudSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(iCloudSyncEnabled, forKey: Keys.iCloudSyncEnabled)
            PersistentSyncRetryCoordinator.shared.setCredentialBackgroundRetriesEnabled(iCloudSyncEnabled)
        }
    }
    @Published public var lastICloudSyncTime: Date?

    /// 按 pluginId 索引的登录状态
    @Published public var loggedInByPluginId: [String: Bool] = [:]

    // MARK: - Bonjour

    @Published public var discoveredDevices: [DiscoveredDevice] = []
    @Published public var isBonjourListening = false
    @Published public private(set) var pairingCode: String?
    @Published public var lastBonjourSyncAt: Date?
    @Published public var lastBonjourSyncedPlatformIds: [String] = []

    // MARK: - Private

    /// 设置项原值，供非主 actor 的同步服务读取（播放列表地址与凭据同属敏感数据，共用此开关）。
    nonisolated public static var iCloudSyncSettingEnabled: Bool {
        UserDefaults.standard.bool(forKey: Keys.iCloudSyncEnabled)
    }

    private enum Keys {
        static let iCloudSyncEnabled = "PlatformCredentialSyncService.iCloudSyncEnabled"
        static let lastICloudSyncTime = "PlatformCredentialSyncService.lastICloudSyncTime"
    }

    private var bonjourListener: NWListener?
    private var bonjourBrowser: NWBrowser?
    private var pairingConnection: NWConnection?
    private var listeningPasskey: BonjourCredentialPairing.Passkey?
    private var isApplyingBonjourPayload = false
    private var nextPairingAttempt = ContinuousClock.now

    // MARK: - Init

    private init() {
        let defaults = UserDefaults.standard
        let storedSyncTime = defaults.object(forKey: Keys.lastICloudSyncTime) as? Double
        let hasSyncSetting = defaults.object(forKey: Keys.iCloudSyncEnabled) != nil
        self.iCloudSyncEnabled = defaults.bool(forKey: Keys.iCloudSyncEnabled)
        if let timeInterval = storedSyncTime {
            self.lastICloudSyncTime = Date(timeIntervalSince1970: timeInterval)
        }
        PersistentSyncRetryCoordinator.shared.setCredentialBackgroundRetriesEnabled(iCloudSyncEnabled)

        Task {
            if !hasSyncSetting || storedSyncTime == nil {
                let legacy = await Self.legacySettings()
                // A user change or a sync completed during discovery takes precedence.
                if let enabled = legacy.enabled, defaults.object(forKey: Keys.iCloudSyncEnabled) == nil {
                    iCloudSyncEnabled = enabled
                }
                if let time = legacy.time, defaults.object(forKey: Keys.lastICloudSyncTime) == nil {
                    defaults.set(time, forKey: Keys.lastICloudSyncTime)
                    lastICloudSyncTime = Date(timeIntervalSince1970: time)
                }
            }
            await refreshAllLoginStatus()
        }
    }

    @concurrent
    private static func legacySettings() async -> (enabled: Bool?, time: Double?) {
        let migration = LegacySessionDefaultsMigration.live()
        let defaults = UserDefaults.standard
        return (
            migration.settingKeys(for: .iCloudSyncEnabled).lazy.compactMap { defaults.object(forKey: $0) as? Bool }.first,
            migration.settingKeys(for: .iCloudSyncTime).lazy.compactMap { defaults.object(forKey: $0) as? Double }.first
        )
    }

    // MARK: - 登录状态查询

    /// 查询指定平台是否已登录
    public func isLoggedIn(pluginId: String) -> Bool {
        loggedInByPluginId[pluginId] ?? false
    }

    /// 刷新单个平台登录状态
    public func refreshLoginStatus(pluginId: String) async {
        if let session = await PlatformSessionManager.shared.getSession(pluginId: pluginId),
           session.state == .authenticated,
           let cookie = session.cookie, !cookie.isEmpty {
            loggedInByPluginId[pluginId] = true
        } else {
            loggedInByPluginId[pluginId] = false
        }
    }

    /// 刷新所有平台登录状态
    public func refreshAllLoginStatus() async {
        let sessions = await PlatformSessionManager.shared.allSessions()
        var status: [String: Bool] = [:]
        for session in sessions {
            let isAuth = session.state == .authenticated
                && session.cookie?.isEmpty == false
            status[session.pluginId] = isAuth
        }
        loggedInByPluginId = status
    }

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

    /// 获取本地已登录的平台名称列表
    public func getLocalAuthenticatedPlatformNames() async -> [String] {
        let sessions = await PlatformSessionManager.shared.allSessions()
        let names = SessionPlatformNames()
        return sessions
            .filter { $0.state == .authenticated && $0.cookie?.isEmpty == false }
            .map { names.displayName(for: $0.pluginId) }
    }

    private static let syncTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    public static func formatSyncTime(_ date: Date) -> String {
        syncTimeFormatter.string(from: date)
    }

    // MARK: - 局域网同步 (Bonjour)

    /// 发现的设备
    public struct DiscoveredDevice: Identifiable, Hashable, Sendable {
        public let id: String
        public let name: String
        public let endpoint: NWEndpoint

        public func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }

        public static func == (lhs: DiscoveredDevice, rhs: DiscoveredDevice) -> Bool {
            lhs.id == rhs.id
        }
    }

    private let bonjourServiceType = "_angellive-cookie._tcp"

    private static var pairingParameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    /// 开始监听（tvOS 端）
    public func startBonjourListener() {
        guard bonjourListener == nil else { return }

        do {
            let listener = try NWListener(using: Self.pairingParameters)
            listener.service = NWListener.Service(name: "AngelLive-tvOS-\(getDeviceName())", type: bonjourServiceType)

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.bonjourListener === listener else { return }
                    switch state {
                    case .ready:
                        self.isBonjourListening = true
                        if self.pairingCode == nil { self.refreshPairingCode() }
                        Logger.info("Bonjour 监听已启动", category: .general)
                    case .failed(let error):
                        Logger.warning("Bonjour 监听失败: \(error)", category: .general)
                        self.stopBonjourListener()
                    case .cancelled:
                        self.stopBonjourListener()
                    default:
                        break
                    }
                }
            }

            listener.newConnectionHandler = { [weak self, weak listener] connection in
                Task { @MainActor in
                    guard let self, let listener, self.bonjourListener === listener else {
                        connection.cancel()
                        return
                    }
                    await self.handleIncomingConnection(connection)
                }
            }

            listener.start(queue: .main)
            bonjourListener = listener
        } catch {
            Logger.warning("创建 Bonjour 监听失败: \(error)", category: .general)
        }
    }

    /// 停止监听
    public func stopBonjourListener() {
        pairingConnection?.cancel()
        pairingConnection = nil
        listeningPasskey = nil
        pairingCode = nil
        bonjourListener?.cancel()
        bonjourListener = nil
        isBonjourListening = false
    }

    public func refreshPairingCode() {
        guard isBonjourListening else { return }
        pairingConnection?.cancel()
        pairingConnection = nil
        rotatePairingCode()
    }

    private func rotatePairingCode() {
        var code: String
        repeat {
            code = BonjourCredentialPairing.newCode(excluding: pairingCode)
            listeningPasskey = try? BonjourCredentialPairing.Passkey(code: code)
        } while listeningPasskey == nil
        pairingCode = code
    }

    /// 开始搜索设备（iOS/macOS 端）
    public func startBonjourBrowsing() {
        guard bonjourBrowser == nil else { return }

        let browser = NWBrowser(for: .bonjour(type: bonjourServiceType, domain: nil), using: .tcp)

        browser.stateUpdateHandler = { state in
            Logger.info("Bonjour browser state: \(state)", category: .general)
        }

        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor in
                guard let self, let browser, self.bonjourBrowser === browser else { return }
                self.discoveredDevices = results.compactMap { result in
                    if case .service(let name, _, _, _) = result.endpoint {
                        return DiscoveredDevice(id: name, name: name, endpoint: result.endpoint)
                    }
                    return nil
                }
            }
        }

        browser.start(queue: .main)
        bonjourBrowser = browser
    }

    /// 停止搜索
    public func stopBonjourBrowsing() {
        bonjourBrowser?.cancel()
        bonjourBrowser = nil
        discoveredDevices = []
    }

    /// 发送所有平台 Cookie 到指定设备（iOS/macOS → tvOS）
    public func sendAllToDevice(_ device: DiscoveredDevice, pairingCode: String) async -> Bool {
        guard !Task.isCancelled, let passkey = try? BonjourCredentialPairing.Passkey(code: pairingCode) else {
            return false
        }
        let connection = NWConnection(to: device.endpoint, using: Self.pairingParameters)
        let deadline = Self.startPairingConnection(connection)
        defer {
            deadline.cancel()
            connection.cancel()
        }
        do {
            return try await withTaskCancellationHandler {
                let channel = try await Self.authenticate(connection, as: .sender, passkey: passkey)
                let sessions = await collectAllPlatformSessions()
                guard !Task.isCancelled, !sessions.isEmpty else { return false }
                let payload = MultiPlatformSyncPayload(sessions: sessions, deviceName: getDeviceName())
                let data = try JSONEncoder().encode(payload)
                guard data.count <= BonjourPayloadBuffer.maximumSize else { return false }
                let sealed = try channel.seal(data)
                var length = UInt32(sealed.count).bigEndian
                let header = withUnsafeBytes(of: &length) { Data($0) }
                try await Self.write(header + sealed, to: connection)
                let receipt = try await Self.read(32, from: connection)
                return channel.verifyReceipt(receipt, for: sealed)
            } onCancel: {
                connection.cancel()
            }
        } catch {
            return false
        }
    }


    private func applyBonjourPayload(_ payload: MultiPlatformSyncPayload, revisions: [String: String]) async {
        var appliedPlatformIds: [String] = []
        for session in payload.sessions {
            guard let pluginId = session.platformId, let revision = revisions[pluginId] else { continue }
            let result = await PlatformSessionManager.shared.loginWithCookieIfUnchanged(
                pluginId: pluginId,
                cookie: session.cookie,
                uid: session.uid,
                source: .bonjour,
                expectedMetadataRevision: revision
            )
            if case .completed(.valid) = result {
                appliedPlatformIds.append(pluginId)
            }
        }
        if !appliedPlatformIds.isEmpty {
            lastBonjourSyncedPlatformIds = appliedPlatformIds
            lastBonjourSyncAt = Date()
        }
        await refreshAllLoginStatus()
        Logger.info("多平台局域网同步完成 (\(payload.sessions.count) 个平台)", category: .general)
    }

    /// 手动设置 Cookie（tvOS 手动输入场景）
    public func setManualCookie(pluginId: String, cookie: String) async -> PlatformSessionValidationResult {
        // UID 提取：从 manifest loginFlow.uidCookieNames 遍历
        let uid = extractUid(from: cookie, pluginId: pluginId)
        let result = await PlatformSessionManager.shared.loginWithCookie(
            pluginId: pluginId,
            cookie: cookie,
            uid: uid,
            source: .manual,
            validateBeforeSave: true
        )
        await refreshLoginStatus(pluginId: pluginId)
        return result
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

    // MARK: - 收集平台 Sessions

    /// 收集所有已认证平台 session 数据（用于 Bonjour/iCloud 同步）
    public func collectAllPlatformSessions() async -> [SyncedCookieData] {
        let sessions = await PlatformSessionManager.shared.allSessions()
        let deviceName = getDeviceName()
        return sessions.compactMap { session in
            guard session.state == .authenticated,
                  let cookie = session.cookie, !cookie.isEmpty else {
                return nil
            }
            return SyncedCookieData(
                cookie: cookie,
                uid: session.uid,
                source: .local,
                deviceName: deviceName,
                platformId: session.pluginId
            )
        }
    }

    // MARK: - Private Helpers

    private func recordICloudSyncTime() {
        let now = Date()
        lastICloudSyncTime = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Keys.lastICloudSyncTime)
    }

    private func handleIncomingConnection(_ connection: NWConnection) async {
        guard pairingConnection == nil, !isApplyingBonjourPayload, ContinuousClock.now >= nextPairingAttempt,
              let passkey = listeningPasskey else {
            connection.cancel()
            return
        }
        pairingConnection = connection
        let deadline = Self.startPairingConnection(connection)
        defer {
            deadline.cancel()
            connection.cancel()
            // A stale callback cannot rotate a newer code after a manual refresh or stop.
            if pairingConnection === connection {
                nextPairingAttempt = .now.advanced(by: .seconds(1))
                refreshPairingCode()
            }
        }
        do {
            let channel = try await Self.authenticate(connection, as: .receiver, passkey: passkey)
            let header = try await Self.read(4, from: connection)
            let size = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (28...(BonjourPayloadBuffer.maximumSize + 28)).contains(size) else { return }
            let sealed = try await Self.read(size, from: connection)
            let data = try channel.open(sealed)
            let payload = try JSONDecoder().decode(MultiPlatformSyncPayload.self, from: data)
            let ids = Set(payload.sessions.compactMap(\.platformId))
            guard !ids.isEmpty, !ids.contains(""), ids.count == payload.sessions.count else { return }
            let revisions = await PlatformSessionManager.shared.bonjourRevisions(for: ids)
            guard pairingConnection === connection else { return }
            // Commit receipt of this payload before awaiting I/O. Import even if the sender
            // disconnects before receiving the authenticated delivery receipt.
            rotatePairingCode()
            isApplyingBonjourPayload = true
            defer { isApplyingBonjourPayload = false }
            try? await Self.write(channel.receipt(for: sealed), to: connection)
            deadline.cancel()
            connection.cancel()
            if pairingConnection === connection { pairingConnection = nil }
            await applyBonjourPayload(payload, revisions: revisions)
        } catch {
            // Every accepted connection gets exactly one attempt, including partial reads.
        }
    }

    private static func startPairingConnection(_ connection: NWConnection) -> Task<Void, Never> {
        connection.start(queue: .main)
        return Task {
            do { try await Task.sleep(for: .seconds(30)) }
            catch { return }
            connection.cancel()
        }
    }

    private static func authenticate(_ connection: NWConnection, as role: BonjourCredentialPairing.Role,
                                     passkey: BonjourCredentialPairing.Passkey) async throws -> BonjourCredentialPairing.Channel {
        try await BonjourCredentialPairing.authenticate(role: role, passkey: passkey) { data in
            try await write(data, to: connection)
        } receive: { count in
            try await read(count, from: connection)
        }
    }

    private static func write(_ data: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private static func read(_ count: Int, from connection: NWConnection) async throws -> Data {
        var buffer = BonjourPayloadBuffer(limit: count)
        var remaining = count
        while remaining > 0 {
            let length = min(remaining, 65_536)
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: BonjourCredentialPairing.PairingError.invalidFrame) }
                }
            }
            remaining -= chunk.count
            if let complete = try buffer.append(chunk, isComplete: remaining == 0) { return complete }
        }
        throw BonjourCredentialPairing.PairingError.invalidFrame
    }

    /// 从 cookie 字符串提取 UID（根据 manifest loginFlow.uidCookieNames）
    private func extractUid(from cookie: String, pluginId: String) -> String? {
        // 常见 uid cookie 名作为 fallback
        let fallbackUidNames: [String] = []
        let uidNames = fallbackUidNames

        let pairs = cookie.components(separatedBy: "; ")
        for name in uidNames {
            for pair in pairs {
                let kv = pair.components(separatedBy: "=")
                if kv.count >= 2 && kv[0].trimmingCharacters(in: .whitespaces) == name {
                    return kv.dropFirst().joined(separator: "=")
                }
            }
        }
        return nil
    }

    /// 异步版本：从 manifest 获取 uidCookieNames 后提取 UID
    public func extractUidAsync(from cookie: String, pluginId: String) async -> String? {
        if let entry = await PlatformLoginRegistry.shared.entry(pluginId: pluginId),
           let names = entry.loginFlow?.uidCookieNames, !names.isEmpty {
            let pairs = cookie.components(separatedBy: "; ")
            for name in names {
                for pair in pairs {
                    let kv = pair.components(separatedBy: "=")
                    if kv.count >= 2 && kv[0].trimmingCharacters(in: .whitespaces) == name {
                        return kv.dropFirst().joined(separator: "=")
                    }
                }
            }
            return nil
        }
        return extractUid(from: cookie, pluginId: pluginId)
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

    private func getDeviceName() -> String {
        #if os(tvOS)
        return UIDevice.current.name
        #elseif os(iOS)
        return UIDevice.current.name
        #elseif os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return "Unknown"
        #endif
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

private extension PlatformSessionManager {
    func bonjourRevisions(for ids: Set<String>) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, metadataRevision(pluginId: $0)) })
    }
}

struct SessionPlatformNames {
    private let runtime: [String: String]
    private let installed: [String: SandboxPluginMetadata]

    init(platforms: [LiveParseJSPlatform] = LiveParseJSPlatformManager.availablePlatforms,
         installed: [String: SandboxPluginMetadata] = SandboxPluginCatalog.installedPluginMap()) {
        self.installed = installed
        runtime = platforms.reduce(into: [:]) { names, platform in
            names[platform.pluginId] = platform.platformName ?? ""
        }
    }

    func displayName(for pluginID: String) -> String {
        for candidate in [runtime[pluginID], installed[pluginID]?.displayName] {
            if let name = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty, name != pluginID {
                return name
            }
        }
        return runtime[pluginID] == nil && installed[pluginID] == nil ? "未安装插件" : "未命名插件"
    }
}
