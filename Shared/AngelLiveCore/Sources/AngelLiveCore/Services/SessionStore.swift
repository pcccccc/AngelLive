import Foundation
import Security

extension PlatformSessionManager {
    public static let shared = PlatformSessionManager(
        defaults: .standard, secretBacking: KeychainStore(service: "com.angellive.session"),
        managesWebLoginData: true
    )

    static func migrateLegacyPluginSessions(
        from legacyIDs: [String],
        to pluginId: String,
        storage: LiveParsePluginStorage,
        registeredPluginIDs: Set<String>,
        migrate: (String, String) -> Void
    ) {
        for legacyID in legacyIDs {
            guard !legacyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  legacyID != pluginId,
                  !registeredPluginIDs.contains(legacyID),
                  storage.listInstalledVersions(pluginId: legacyID).isEmpty else { continue }
            migrate(legacyID, pluginId)
        }
    }
}

struct LegacySessionDefaultsMigration {
    enum Field: CaseIterable, Hashable {
        case cookie, uid, iCloudSyncEnabled, iCloudSyncTime

        func keys(in migration: ManifestSessionMigration) -> [String] {
            switch self {
            case .cookie: migration.userDefaultsCookieKeys ?? []
            case .uid: migration.userDefaultsUIDKeys ?? []
            case .iCloudSyncEnabled: migration.legacyICloudSyncEnabledKeys ?? []
            case .iCloudSyncTime: migration.legacyICloudSyncTimeKeys ?? []
            }
        }
    }

    private struct Claim: Hashable {
        let pluginId: String
        let field: Field
    }

    private let activeMigrations: [String: ManifestSessionMigration]
    private let trustedMigrations: [String: [ManifestSessionMigration]]
    private let claims: [String: Set<Claim>]
    private let cleanupOwners: [String: Set<String>]
    private static let protectedNamespaces = [
        "angellive", "angellivemacos", "appfavoritemodel", "platformcredentialsyncservice",
        "simplelive.history", "com.apple"
    ]
    private static let protectedSystemPrefixes = ["ns", "apple", "webkit"]
    private static let legacyCookieSettingsNamespace = "simplelive.setting"

    init(platforms: [LiveParseJSPlatform], trustedMigrations: [String: [ManifestSessionMigration]]) {
        var active: [String: ManifestSessionMigration] = [:]
        var claims: [String: Set<Claim>] = [:]
        var cleanupOwners: [String: Set<String>] = [:]

        func recordClaims(pluginId: String, migration: ManifestSessionMigration) {
            for field in Field.allCases {
                for key in Self.validKeys(field.keys(in: migration)) {
                    claims[key, default: []].insert(Claim(pluginId: pluginId, field: field))
                }
            }
            for key in Self.validKeys(migration.cleanupUserDefaultsKeys ?? []) {
                cleanupOwners[key, default: []].insert(pluginId)
            }
        }

        for (pluginId, migrations) in trustedMigrations {
            for migration in migrations {
                recordClaims(pluginId: pluginId, migration: migration)
            }
        }
        for platform in platforms {
            guard let migration = platform.sessionMigration else { continue }
            active[platform.pluginId] = migration
            recordClaims(pluginId: platform.pluginId, migration: migration)
        }

        activeMigrations = active
        self.trustedMigrations = trustedMigrations
        self.claims = claims
        self.cleanupOwners = cleanupOwners
    }

    static func live(platforms: [LiveParseJSPlatform] = LiveParseJSPlatformManager.availablePlatforms) -> Self {
        Self(platforms: platforms, trustedMigrations: bundledMigrations)
    }

    func eligibleKeys(for field: Field, pluginId: String) -> [String] {
        guard let active = activeMigrations[pluginId], let trusted = trustedMigrations[pluginId] else { return [] }
        let trustedKeys = Set(trusted.flatMap { Self.validKeys(field.keys(in: $0)) })
        return Self.validKeys(field.keys(in: active)).filter { key in
            trustedKeys.contains(key)
                && (field == .cookie || !Self.isLegacyCookieSettingsKey(key.lowercased()))
                && claims[key] == [Claim(pluginId: pluginId, field: field)]
                && (cleanupOwners[key]?.isSubset(of: [pluginId]) ?? true)
        }
    }

    func settingKeys(for field: Field) -> [String] {
        let owners = activeMigrations.keys.map { eligibleKeys(for: field, pluginId: $0) }.filter { !$0.isEmpty }
        return owners.count == 1 ? owners[0] : []
    }

    @discardableResult
    func migrateCredential(
        pluginId: String,
        defaults: UserDefaults,
        save: (String, String?) throws -> Void
    ) rethrows -> Bool {
        func firstValue(for field: Field) -> (key: String, value: String)? {
            for key in eligibleKeys(for: field, pluginId: pluginId) {
                if let value = defaults.object(forKey: key) as? String,
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return (key, value)
                }
            }
            return nil
        }

        guard let cookie = firstValue(for: .cookie) else { return false }
        let uid = firstValue(for: .uid)
        try save(cookie.value, uid?.value)

        let activeCleanup = Set(Self.validKeys(activeMigrations[pluginId]?.cleanupUserDefaultsKeys ?? []))
        let trustedCleanup = Set((trustedMigrations[pluginId] ?? []).flatMap {
            Self.validKeys($0.cleanupUserDefaultsKeys ?? [])
        })
        let cleanup = activeCleanup.intersection(trustedCleanup)
        for item in [cookie, uid].compactMap({ $0 }) where cleanup.contains(item.key) {
            if defaults.object(forKey: item.key) as? String == item.value {
                defaults.removeObject(forKey: item.key)
            }
        }
        return true
    }

    private static func validKeys(_ keys: [String]) -> [String] {
        keys.filter { key in
            // The historical keys use dot-separated ASCII letters. Validate the
            // original spelling before comparing claims or passing a key to defaults.
            let components = key.split(separator: ".", omittingEmptySubsequences: false)
            guard !key.isEmpty,
                  components.allSatisfy({ component in
                      !component.isEmpty && component.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) }
                  }) else { return false }
            let lowercaseKey = key.lowercased()
            if isLegacyCookieSettingsKey(lowercaseKey) {
                // The old host kept its standalone Cookie under this settings namespace.
                return components.count == 3 && lowercaseKey.hasSuffix("cookie")
            }
            return !protectedNamespaces.contains { lowercaseKey == $0 || lowercaseKey.hasPrefix($0 + ".") }
                && !protectedSystemPrefixes.contains { lowercaseKey.hasPrefix($0) }
        }
    }

    private static func isLegacyCookieSettingsKey(_ lowercaseKey: String) -> Bool {
        lowercaseKey == legacyCookieSettingsNamespace || lowercaseKey.hasPrefix(legacyCookieSettingsNamespace + ".")
    }

    // Only host-bundled declarations authorize reads from the old shared defaults domain.
    private static let bundledMigrations: [String: [ManifestSessionMigration]] = {
        var migrations: [String: [ManifestSessionMigration]] = [:]
        for entry in BuiltInPluginIndex.entries(in: .main) {
            guard let manifest = try? entry.manifest.get(),
                  let migration = manifest.sessionMigration else { continue }
            migrations[manifest.pluginId, default: []].append(migration)
        }
        return migrations
    }()
}

// MARK: - SessionStore

protocol SessionSecretBacking: Sendable {
    func read(account: String) -> Data?
    func write(_ data: Data, account: String) throws
    func delete(account: String)
}

final class SessionStore {

    private struct SessionMetadata: Codable {
        let uid: String?
        let source: PlatformSessionSource
        let state: PlatformSessionState
        let expireAt: Date?
        let updatedAt: Date
        let liveType: String?
    }

    private struct SessionSensitivePayload: Codable {
        let cookie: String?
        let csrf: String?
        let refreshToken: String?
    }

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let keychain: any SessionSecretBacking

    init(defaults: UserDefaults, secretBacking: any SessionSecretBacking) {
        self.defaults = defaults
        self.keychain = secretBacking
    }

    func updateSensitiveCookie(for pluginId: String, cookie: String) throws {
        guard let previous = loadSensitivePayload(for: pluginId) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let replacement = SessionSensitivePayload(cookie: cookie, csrf: previous.csrf, refreshToken: previous.refreshToken)
        try keychain.write(encoder.encode(replacement), account: keychainAccount(for: pluginId))
    }

    func loadSession(for pluginId: String) -> PlatformSession? {
        migrateLegacyIfNeeded(for: pluginId)

        guard let metadataData = defaults.data(forKey: metadataKey(for: pluginId)),
              let metadata = try? decoder.decode(SessionMetadata.self, from: metadataData) else {
            return nil
        }

        let sensitive = loadSensitivePayload(for: pluginId)
        return PlatformSession(
            pluginId: pluginId,
            liveType: metadata.liveType,
            cookie: sensitive?.cookie,
            csrf: sensitive?.csrf,
            refreshToken: sensitive?.refreshToken,
            uid: metadata.uid,
            expireAt: metadata.expireAt,
            source: metadata.source,
            state: metadata.state,
            updatedAt: metadata.updatedAt
        )
    }

    func loadAllSessions() -> [PlatformSession] {
        // 遍历已安装插件 + manifest 可发现插件（防止插件暂时卸载时会话丢失）
        let manifestPluginIds = LiveParseJSPlatformManager.availablePlatforms.filter { !$0.isHostProvided }.map(\.pluginId)
        let pluginIds = Set(SandboxPluginCatalog.installedPluginIds() + manifestPluginIds)
        return pluginIds.compactMap { loadSession(for: $0) }
    }

    func saveSession(_ session: PlatformSession) throws {
        let metadata = SessionMetadata(
            uid: session.uid,
            source: session.source,
            state: session.state,
            expireAt: session.expireAt,
            updatedAt: session.updatedAt,
            liveType: session.liveType
        )
        let sensitive = SessionSensitivePayload(
            cookie: session.cookie,
            csrf: session.csrf,
            refreshToken: session.refreshToken
        )
        // 两段数据先完成编码，再原子更新 Keychain，最后提交 metadata。
        // 任何敏感项写入失败都不会删除旧 secret 或留下“已登录但无 Cookie”。
        let metadataData = try encoder.encode(metadata)
        let sensitiveData = try encoder.encode(sensitive)
        try keychain.write(sensitiveData, account: keychainAccount(for: session.pluginId))
        defaults.set(metadataData, forKey: metadataKey(for: session.pluginId))

        defaults.set(true, forKey: migrationKey(for: session.pluginId))
    }

    func clearSession(for pluginId: String) {
        defaults.set(true, forKey: migrationKey(for: pluginId))
        defaults.removeObject(forKey: metadataKey(for: pluginId))
        keychain.delete(account: keychainAccount(for: pluginId))
    }

    private func migrateLegacyIfNeeded(for pluginId: String) {
        guard !defaults.bool(forKey: migrationKey(for: pluginId)) else { return }
        let platforms = LiveParseJSPlatformManager.availablePlatforms
        guard let platform = platforms.last(where: { $0.pluginId == pluginId }),
              let migration = platform.sessionMigration else { return }

        guard defaults.object(forKey: metadataKey(for: pluginId)) == nil else {
            defaults.set(true, forKey: migrationKey(for: pluginId))
            return
        }
        if let legacyIDs = migration.legacyPluginIds, !legacyIDs.isEmpty {
            PlatformSessionManager.migrateLegacyPluginSessions(
                from: legacyIDs,
                to: pluginId,
                storage: LiveParsePlugins.shared.storage,
                registeredPluginIDs: Set(platforms.map(\.pluginId)),
                migrate: migrateLegacyRawKeyed(from:to:)
            )
        }

        // An existing session, including one recovered from the old keyed store,
        // takes precedence over the standalone legacy Cookie.
        guard defaults.object(forKey: metadataKey(for: pluginId)) == nil,
              migration.userDefaultsCookieKeys?.isEmpty == false else {
            defaults.set(true, forKey: migrationKey(for: pluginId))
            return
        }
        let defaultsMigration = LegacySessionDefaultsMigration.live(platforms: platforms)
        guard !defaultsMigration.eligibleKeys(for: .cookie, pluginId: pluginId).isEmpty else { return }

        do {
            try defaultsMigration.migrateCredential(pluginId: pluginId, defaults: defaults) { cookie, uid in
                try saveSession(PlatformSession(
                    pluginId: pluginId,
                    liveType: platform.liveType.rawValue,
                    cookie: cookie,
                    uid: uid,
                    source: .legacy,
                    state: cookie.matchesAnyMarker(migration.authCookieMarkers) ? .authenticated : .invalid,
                    updatedAt: Date()
                ))
            }
            defaults.set(true, forKey: migrationKey(for: pluginId))
        } catch {
            Logger.warning("无法安全保存旧登录凭据，将保留旧数据以供重试", category: .general)
        }
    }

    private func migrateLegacyRawKeyed(from legacyRaw: String, to pluginId: String) {
        let legacyMetadataKey = "AngelLive.SessionStore.\(legacyRaw).metadata"
        let legacyKeychainAccount = "session.\(legacyRaw)"

        if let legacyMetadataData = defaults.data(forKey: legacyMetadataKey) {
            defaults.set(legacyMetadataData, forKey: metadataKey(for: pluginId))
            defaults.removeObject(forKey: legacyMetadataKey)
        }

        if let legacyData = keychain.read(account: legacyKeychainAccount) {
            if (try? keychain.write(legacyData, account: keychainAccount(for: pluginId))) != nil {
                keychain.delete(account: legacyKeychainAccount)
            }
        }
    }

    private func loadSensitivePayload(for pluginId: String) -> SessionSensitivePayload? {
        guard let data = keychain.read(account: keychainAccount(for: pluginId)) else { return nil }
        return try? decoder.decode(SessionSensitivePayload.self, from: data)
    }

    private func metadataKey(for pluginId: String) -> String {
        "AngelLive.SessionStore.\(pluginId).metadata"
    }

    private func migrationKey(for pluginId: String) -> String {
        "AngelLive.SessionStore.\(pluginId).migrated.v2"
    }

    private func keychainAccount(for pluginId: String) -> String {
        "session.\(pluginId)"
    }
}

private extension String {
    func matchesAnyMarker(_ markers: [String]?) -> Bool {
        guard let markers, !markers.isEmpty else {
            return !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return markers.contains { marker in
            let normalized = marker.trimmingCharacters(in: .whitespacesAndNewlines)
            return !normalized.isEmpty && localizedCaseInsensitiveContains(normalized)
        }
    }
}

private enum KeychainStoreError: Error {
    case unexpectedStatus(OSStatus)
}

private struct KeychainStore: SessionSecretBacking {
    let service: String

    func write(_ data: Data, account: String) throws {
        let query = baseQuery(account: account)
        let update = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainStoreError.unexpectedStatus(updateStatus)
        }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainStoreError.unexpectedStatus(addStatus)
        }
    }

    func read(account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    func delete(account: String) {
        let query = baseQuery(account: account)
        SecItemDelete(query as CFDictionary)
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}
