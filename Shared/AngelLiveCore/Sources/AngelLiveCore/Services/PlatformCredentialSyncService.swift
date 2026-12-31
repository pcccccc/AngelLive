//
//  PlatformCredentialSyncService.swift
//  AngelLiveCore
//
//  通用凭证同步服务：iCloud (CloudKit) + Bonjour 局域网同步。
//  全部平台统一走 PlatformSessionManager。
//

import Foundation
import Network
import CloudKit
#if canImport(UIKit)
import UIKit
#endif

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

    func recordICloudSyncTime() {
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

    func getDeviceName() -> String {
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
}

private extension PlatformSessionManager {
    func bonjourRevisions(for ids: Set<String>) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, metadataRevision(pluginId: $0)) })
    }
}
