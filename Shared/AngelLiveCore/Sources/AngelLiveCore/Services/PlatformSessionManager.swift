//
//  PlatformSessionManager.swift
//  AngelLiveCore
//
//  Created by Codex on 2026/2/17.
//

import CryptoKit
import Foundation
import Security
#if os(iOS) || os(macOS)
import WebKit
#endif

public extension Notification.Name {
    /// The object is a plugin ID. Posted only after a committed session mutation.
    static let platformSessionMetadataDidChange = Notification.Name("AngelLive.platformSessionMetadataDidChange")
}

public enum PlatformSessionState: String, Codable, Sendable {
    case anonymous
    case authenticated
    case expired
    case invalid
}

public enum PlatformSessionSource: String, Codable, Sendable {
    case local
    case iCloud
    case bonjour
    case manual
    case legacy
}

public enum PlatformSessionValidationResult: Sendable {
    case valid
    case invalid(reason: String)
    case expired
    case networkError(String)
}

public enum ConditionalSessionLoginResult: Sendable {
    case completed(PlatformSessionValidationResult)
    case stale
}

/// 插件侧 `validateCredential` / `getCredentialStatus` 的标准返回结构。
public struct CredentialStatus: Codable, Sendable {
    public let state: String
    public let expireAt: Double?
    public let userId: String?
    public let userName: String?
    public let message: String?
    public let clientId: String?
    public let credentialKind: String?
    public let authorizationType: String?
    public let tokenType: String?

    public init(
        state: String,
        expireAt: Double? = nil,
        userId: String? = nil,
        userName: String? = nil,
        message: String? = nil,
        clientId: String? = nil,
        credentialKind: String? = nil,
        authorizationType: String? = nil,
        tokenType: String? = nil
    ) {
        self.state = state
        self.expireAt = expireAt
        self.userId = userId
        self.userName = userName
        self.message = message
        self.clientId = clientId
        self.credentialKind = credentialKind
        self.authorizationType = authorizationType
        self.tokenType = tokenType
    }
}

public struct PlatformSession: Codable, Sendable {
    public let pluginId: String
    /// 关联的 liveType（rawValue），便于 UI 层查 manifest/icon。
    public var liveType: String?
    public var cookie: String?
    public var csrf: String?
    public var refreshToken: String?
    public var uid: String?
    public var expireAt: Date?
    public var source: PlatformSessionSource
    public var state: PlatformSessionState
    public var updatedAt: Date

    public init(
        pluginId: String,
        liveType: String? = nil,
        cookie: String?,
        csrf: String? = nil,
        refreshToken: String? = nil,
        uid: String? = nil,
        expireAt: Date? = nil,
        source: PlatformSessionSource = .local,
        state: PlatformSessionState = .anonymous,
        updatedAt: Date = Date()
    ) {
        self.pluginId = pluginId
        self.liveType = liveType
        self.cookie = cookie
        self.csrf = csrf
        self.refreshToken = refreshToken
        self.uid = uid
        self.expireAt = expireAt
        self.source = source
        self.state = state
        self.updatedAt = updatedAt
    }
}

public struct PlatformSessionData: Sendable {
    public var cookie: String?
    public var csrf: String?
    public var refreshToken: String?
    public var uid: String?
    public var expireAt: Date?
    public var source: PlatformSessionSource
    public var state: PlatformSessionState
    public var liveType: String?

    public init(
        cookie: String?,
        csrf: String? = nil,
        refreshToken: String? = nil,
        uid: String? = nil,
        expireAt: Date? = nil,
        source: PlatformSessionSource,
        state: PlatformSessionState,
        liveType: String? = nil
    ) {
        self.cookie = cookie
        self.csrf = csrf
        self.refreshToken = refreshToken
        self.uid = uid
        self.expireAt = expireAt
        self.source = source
        self.state = state
        self.liveType = liveType
    }
}

public extension ManifestLoginFlow {
    static func matchesWebDomain(_ domain: String, allowedDomains: [String]) -> Bool {
        func normalized(_ raw: String) -> Substring {
            raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().drop(while: { $0 == "." })
        }

        let host = normalized(domain)
        guard !host.isEmpty else { return false }
        return allowedDomains.contains {
            let allowed = normalized($0)
            return !allowed.isEmpty && (host == allowed || host.hasSuffix(".\(allowed)"))
        }
    }
}

public actor PlatformSessionManager {
    public static let shared = PlatformSessionManager(
        defaults: .standard, secretBacking: KeychainStore(service: "com.angellive.session"),
        managesWebLoginData: true
    )

    /// The manifest plugin ID is the profile identity. Keep the namespace and
    /// derivation stable so the same plugin reopens its data store after updates.
    public static func webLoginDataStoreIdentifier(pluginId: String) -> UUID {
        let name = "AngelLive.web-login-data-store.v1:\(pluginId.precomposedStringWithCanonicalMapping)"
        var bytes = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80 // UUID version 8 (custom derivation)
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 9562 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    #if os(iOS) || os(macOS)
    @MainActor
    public static func webLoginDataStore(pluginId: String, usesEphemeralSession: Bool) -> WKWebsiteDataStore {
        if usesEphemeralSession {
            return .nonPersistent()
        }
        return WKWebsiteDataStore(forIdentifier: webLoginDataStoreIdentifier(pluginId: pluginId))
    }

    @MainActor
    public static func clearWebLoginData(pluginId: String) async {
        // A profile can also contain data from redirects and identity providers.
        // All of its data belongs to this plugin, regardless of website domain.
        let dataStore = webLoginDataStore(pluginId: pluginId, usesEphemeralSession: false)
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
    #endif

    private enum CredentialAcquireResult: Sendable {
        case acquired
        case cancelled
        case timedOut
    }

    private enum CredentialAcquireError: Error {
        case timedOut
    }

    private struct CredentialOperationWaiter {
        let id: UUID
        let continuation: CheckedContinuation<CredentialAcquireResult, Never>
        let timeoutTask: Task<Void, Never>?
    }

    private struct LoginAttemptToken: Sendable {
        let pluginKey: String
        let generation: UInt
        /// 多个可重入登录重叠时沿用最早尝试前的稳定快照，不能把另一个
        /// 尚未完成的候选 Cookie 当成回滚基线。
        let previousVaultSession: LiveParsePlatformSession?
    }

    private let store: SessionStore
    private let metadataRevisions: PlatformSessionMetadataRevisionStore
    private let now: @Sendable () -> Date
    private let managesWebLoginData: Bool
    private var renewalInFlightTasks: [String: Task<Bool, Never>] = [:]
    private struct RenewalCooldown {
        let cookieDigest: SHA256.Digest
        let retryAfter: Date
    }
    private var renewalCooldowns: [String: RenewalCooldown] = [:]
    // Only durable authentication commits can satisfy a rejected credential.
    private var lastCommittedAuthRevisions: [String: String] = [:]
    private var loginAttemptGenerations: [String: UInt] = [:]
    private var activeLoginAttempts: [String: LoginAttemptToken] = [:]
    private var credentialOperationOwners: Set<String> = []
    private var credentialOperationWaiters: [String: [CredentialOperationWaiter]] = [:]

    init(
        defaults: UserDefaults,
        secretBacking: any SessionSecretBacking,
        metadataRevisions: PlatformSessionMetadataRevisionStore? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        managesWebLoginData: Bool = false
    ) {
        self.store = SessionStore(defaults: defaults, secretBacking: secretBacking)
        self.metadataRevisions = metadataRevisions ?? PlatformSessionMetadataRevisionStore(defaults: defaults)
        self.now = now
        self.managesWebLoginData = managesWebLoginData
    }

    public func getSession(pluginId: String) -> PlatformSession? {
        store.loadSession(for: pluginId)
    }

    /// Includes explicit logout of an already absent session. Read-only hydration
    /// does not change this persisted generation.
    public func metadataRevision(pluginId: String) -> String {
        metadataRevisions.revision(pluginId: pluginId)
    }

    /// Publish persisted state into the runtime vault under the same per-plugin
    /// barrier used by login and validation. Loading outside this actor and
    /// writing later can overwrite an in-flight QR candidate or a newer login.
    public func hydratePersistedSessionToRuntime(pluginId: String) async {
        let canonical = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        let pluginKey = canonical.isEmpty
            ? pluginId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : canonical
        do {
            try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(30))
        } catch {
            return
        }
        defer { releaseCredentialOperation(for: pluginKey) }
        guard !Task.isCancelled, activeLoginAttempts[pluginKey] == nil else { return }

        let previous = LiveParsePlatformSessionVault.session(for: pluginId)
        let current = publishPersistedSessionToVault(pluginId: pluginId)
        let revision = LiveParsePlatformSessionVault.revision(for: pluginId)
        guard let previous, previous.revision != revision else { return }
        if let current {
            PlatformSessionLiveParseBridge.syncSessionToLiveParse(current, expectedVaultRevision: revision)
        } else {
            PlatformSessionLiveParseBridge.clearForPlatform(pluginId: pluginId, expectedVaultRevision: revision)
        }
    }

    public func ensureHydratedToRuntime(pluginId: String) async {
        guard LiveParsePlatformSessionVault.session(for: pluginId) == nil else { return }
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        do {
            try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(10))
        } catch {
            return
        }
        defer { releaseCredentialOperation(for: pluginKey) }
        guard !Task.isCancelled, activeLoginAttempts[pluginKey] == nil,
              LiveParsePlatformSessionVault.session(for: pluginId) == nil else { return }
        publishPersistedSessionToVault(pluginId: pluginId)
    }

    @discardableResult
    private func publishPersistedSessionToVault(pluginId: String) -> PlatformSession? {
        let session = store.loadSession(for: pluginId)
        if let session {
            LiveParsePlatformSessionVault.update(platformId: pluginId, cookie: session.cookie ?? "", uid: session.uid)
        } else {
            let previous = LiveParsePlatformSessionVault.session(for: pluginId)
            if previous?.cookie != "" || previous?.uid != nil {
                LiveParsePlatformSessionVault.clear(platformId: pluginId)
            }
        }
        return session
    }

    func persistSlidingCookieRotation(
        pluginId: String, expectedRevision: String, updates: [String: String], removals: Set<String>
    ) {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        guard !Task.isCancelled, activeLoginAttempts[pluginKey] == nil,
              store.loadSession(for: pluginId)?.state == .authenticated,
              let previous = LiveParsePlatformSessionVault.session(for: pluginId),
              let rotated = LiveParsePlatformSessionVault.applySlidingCookieRotation(
                  platformId: pluginId, expectedRevision: expectedRevision, updates: updates, removals: removals
              ) else { return }
        do {
            try store.updateSensitiveCookie(for: pluginId, cookie: rotated.cookie)
            // Keep any active renewal cooldown attached to the same ticket lineage.
            if let cooldown = renewalCooldowns[pluginKey],
               cooldown.cookieDigest == SHA256.hash(data: Data(previous.cookie.utf8)) {
                renewalCooldowns[pluginKey] = RenewalCooldown(
                    cookieDigest: SHA256.hash(data: Data(rotated.cookie.utf8)), retryAfter: cooldown.retryAfter
                )
            }
        } catch {
            LiveParsePlatformSessionVault.restore(
                platformId: pluginId, session: previous, replacingRevision: rotated.revision
            )
        }
    }

    @discardableResult
    public func loginWithCookie(
        pluginId: String,
        cookie: String,
        uid: String? = nil,
        liveType: String? = nil,
        source: PlatformSessionSource = .local,
        validateBeforeSave: Bool = true,
        /// 扫码等替换式登录应传 true：只有新凭据校验为 valid 才覆盖旧会话；
        /// expired/invalid/网络失败或任务取消都会恢复校验前的运行时凭据。
        preserveExistingSessionOnFailure: Bool = false,
        /// 旧网页登录为兼容历史插件允许 fail-open；扫码协议必须传 true，
        /// 只有 validateCredential 明确返回 state=valid 才能提交正式凭据。
        requireExplicitValid: Bool = false,
        /// Optional validation-only deadline. It ends before the durable save,
        /// so a timeout can restore the previous vault session without racing
        /// an already-committed login result.
        validationTimeout: Duration? = nil
    ) async -> PlatformSessionValidationResult {
        await loginWithCookie(
            pluginId: pluginId,
            cookie: cookie,
            uid: uid,
            liveType: liveType,
            source: source,
            validateBeforeSave: validateBeforeSave,
            preserveExistingSessionOnFailure: preserveExistingSessionOnFailure,
            requireExplicitValid: requireExplicitValid,
            validationTimeout: validationTimeout,
            runtimeLease: nil
        )
    }

    @discardableResult
    func loginWithCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        liveType: String?,
        source: PlatformSessionSource,
        validateBeforeSave: Bool,
        preserveExistingSessionOnFailure: Bool,
        requireExplicitValid: Bool,
        validationTimeout: Duration?,
        runtimeLease: LiveParsePluginRuntimeLease?
    ) async -> PlatformSessionValidationResult {
        let outcome = await performLoginWithCookie(
            pluginId: pluginId, cookie: cookie, uid: uid, liveType: liveType,
            source: source, validateBeforeSave: validateBeforeSave,
            preserveExistingSessionOnFailure: preserveExistingSessionOnFailure,
            requireExplicitValid: requireExplicitValid,
            validationTimeout: validationTimeout, runtimeLease: runtimeLease,
            expectedMetadataRevision: nil
        )
        switch outcome {
        case .completed(let result): return result
        case .stale: return .networkError("本地登录状态已变化")
        }
    }

    /// A retry of a user-authorized download must not overwrite a later logout
    /// or login. Validation and the final conditional commit share this actor.
    public func loginWithCookieIfUnchanged(
        pluginId: String,
        cookie: String,
        uid: String? = nil,
        liveType: String? = nil,
        source: PlatformSessionSource = .iCloud,
        expectedMetadataRevision: String
    ) async -> ConditionalSessionLoginResult {
        await performLoginWithCookie(
            pluginId: pluginId, cookie: cookie, uid: uid, liveType: liveType,
            source: source, validateBeforeSave: true,
            preserveExistingSessionOnFailure: true, requireExplicitValid: false,
            validationTimeout: nil, runtimeLease: nil,
            expectedMetadataRevision: expectedMetadataRevision
        )
    }

    private func performLoginWithCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        liveType: String?,
        source: PlatformSessionSource,
        validateBeforeSave: Bool,
        preserveExistingSessionOnFailure: Bool,
        requireExplicitValid: Bool,
        validationTimeout: Duration?,
        runtimeLease: LiveParsePluginRuntimeLease?,
        expectedMetadataRevision: String?
    ) async -> ConditionalSessionLoginResult {
        if let expectedMetadataRevision,
           metadataRevision(pluginId: pluginId) != expectedMetadataRevision {
            return .stale
        }
        let normalizedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieLength = normalizedCookie.count
        guard !normalizedCookie.isEmpty else {
            // 空输入不是一次候选登录，不能让它 supersede 正在校验的事务。
            let entryId = await MainActor.run {
                PluginConsoleService.shared.log(tag: "Credential", method: "login", status: .loading)
            }
            await MainActor.run {
                PluginConsoleService.shared.updateRequest(
                    id: entryId,
                    body: "pluginId: \(pluginId)\ncookieLength: 0"
                )
            }
            await Self.finishCredentialEntry(
                id: entryId,
                start: Date(),
                status: .error,
                errorMessage: "Cookie 为空"
            )
            return .completed(.invalid(reason: "Cookie 为空"))
        }

        // 必须在第一个 await 之前登记。actor 方法可重入，较新的登录应使较旧
        // 校验结果失效，避免迟到结果覆盖用户刚完成的另一条登录/同步操作。
        let attempt = beginLoginAttempt(pluginId: pluginId)
        let acquisitionClock = ContinuousClock()
        let acquisitionStartedAt = acquisitionClock.now
        do {
            try await acquireCredentialOperation(
                for: attempt.pluginKey,
                timeout: validationTimeout
            )
        } catch is CancellationError {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            return cancelledLoginResult(pluginId: pluginId, expectedRevision: expectedMetadataRevision)
        } catch {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            return .completed(.networkError("扫码凭据校验超时"))
        }
        defer { releaseCredentialOperation(for: attempt.pluginKey) }
        let remainingValidationTimeout: Duration?
        if let validationTimeout {
            let elapsed = acquisitionStartedAt.duration(to: acquisitionClock.now)
            let remaining = validationTimeout - elapsed
            guard remaining > .zero else {
                restoreAndFinishLoginAttemptIfCurrent(
                    attempt,
                    shouldRestore: preserveExistingSessionOnFailure
                )
                return .completed(.networkError("扫码凭据校验超时"))
            }
            remainingValidationTimeout = remaining
        } else {
            remainingValidationTimeout = nil
        }
        let consoleEntryId = await MainActor.run {
            PluginConsoleService.shared.log(tag: "Credential", method: "login", status: .loading)
        }
        let consoleStart = Date()
        await MainActor.run {
            PluginConsoleService.shared.updateRequest(
                id: consoleEntryId,
                body: """
                pluginId: \(pluginId)
                hasUID: \(uid?.isEmpty == false)
                liveType: \(liveType ?? "-")
                source: \(source)
                validateBeforeSave: \(validateBeforeSave)
                cookieLength: \(cookieLength)
                """
            )
        }
        guard isCurrentLoginAttempt(attempt), !Task.isCancelled else {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            await Self.finishCredentialEntry(
                id: consoleEntryId,
                start: consoleStart,
                status: .error,
                errorMessage: "登录已取消或被新的操作替代"
            )
            return cancelledLoginResult(pluginId: pluginId, expectedRevision: expectedMetadataRevision)
        }

        let validationResult: PlatformSessionValidationResult
        if validateBeforeSave {
            if let remainingValidationTimeout {
                validationResult = await validateCookie(
                    pluginId: pluginId,
                    cookie: normalizedCookie,
                    uid: uid,
                    useIsolatedCredential: true,
                    runtimeLease: runtimeLease,
                    requireExplicitValid: requireExplicitValid,
                    timeout: remainingValidationTimeout
                )
            } else {
                validationResult = await validateCookie(
                    pluginId: pluginId,
                    cookie: normalizedCookie,
                    uid: uid,
                    useIsolatedCredential: true,
                    runtimeLease: runtimeLease,
                    requireExplicitValid: requireExplicitValid
                )
            }
        } else {
            validationResult = .valid
        }

        // 校验可能忽略协作式取消。持久化前必须重新检查，且下面直到
        // updateSession 之间没有 suspension point，避免已取消扫码覆盖旧账号。
        guard isCurrentLoginAttempt(attempt), !Task.isCancelled,
              expectedMetadataRevision == nil || metadataRevision(pluginId: pluginId) == expectedMetadataRevision else {
            restoreAndFinishLoginAttemptIfCurrent(
                attempt,
                shouldRestore: preserveExistingSessionOnFailure
            )
            await Self.finishCredentialEntry(
                id: consoleEntryId,
                start: consoleStart,
                status: .error,
                errorMessage: "登录已取消或被新的操作替代"
            )
            return cancelledLoginResult(pluginId: pluginId, expectedRevision: expectedMetadataRevision)
        }

        var committedResult = validationResult
        switch validationResult {
        case .valid:
            let sessionData = PlatformSessionData(
                cookie: normalizedCookie,
                uid: uid,
                source: source,
                state: .authenticated,
                liveType: liveType
            )
            do {
                try persistSession(pluginId: pluginId, data: sessionData)
            } catch {
                restoreVaultSession(for: attempt)
                committedResult = .invalid(reason: "无法安全保存登录凭据")
            }
        case .expired:
            if preserveExistingSessionOnFailure {
                restoreVaultSession(for: attempt)
            } else {
                let sessionData = PlatformSessionData(
                    cookie: normalizedCookie,
                    uid: uid,
                    source: source,
                    state: .expired,
                    liveType: liveType
                )
                do {
                    try persistSession(pluginId: pluginId, data: sessionData)
                } catch {
                    restoreVaultSession(for: attempt)
                    committedResult = .invalid(reason: "无法安全保存登录凭据")
                }
            }
        case .invalid, .networkError:
            if preserveExistingSessionOnFailure {
                restoreVaultSession(for: attempt)
            }
        }
        finishLoginAttemptIfCurrent(attempt)

        let consoleSummary = Self.credentialDescription(for: committedResult)
        let consoleStatus: PluginConsoleEntryStatus
        switch committedResult {
        case .valid, .expired:
            consoleStatus = .success
        case .invalid, .networkError:
            consoleStatus = .error
        }
        await Self.finishCredentialEntry(
            id: consoleEntryId,
            start: consoleStart,
            status: consoleStatus,
            responseBody: consoleStatus == .success ? consoleSummary : nil,
            errorMessage: consoleStatus == .error ? consoleSummary : nil
        )

        return .completed(committedResult)
    }

    private func cancelledLoginResult(
        pluginId: String,
        expectedRevision: String?
    ) -> ConditionalSessionLoginResult {
        if let expectedRevision, metadataRevision(pluginId: pluginId) != expectedRevision {
            return .stale
        }
        return .completed(.networkError("登录已取消或被新的操作替代"))
    }

    public func updateSession(pluginId: String, data: PlatformSessionData) {
        invalidateLoginAttempts(pluginId: pluginId)
        do {
            try persistSession(pluginId: pluginId, data: data)
        } catch {
            Logger.error("Failed to persist platform session: \(pluginId)", category: .plugin)
        }
    }

    private func persistSession(pluginId: String, data: PlatformSessionData) throws {
        let session = PlatformSession(
            pluginId: pluginId,
            liveType: data.liveType,
            cookie: data.cookie,
            csrf: data.csrf,
            refreshToken: data.refreshToken,
            uid: data.uid,
            expireAt: data.expireAt,
            source: data.source,
            state: data.state,
            updatedAt: Date()
        )
        try store.saveSession(session)
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        renewalCooldowns.removeValue(forKey: pluginKey)
        metadataRevisions.recordMutation(pluginId: pluginId)
        LiveParsePlatformSessionVault.update(
            platformId: pluginId,
            cookie: session.cookie ?? "",
            uid: session.uid
        )
        let revision = LiveParsePlatformSessionVault.revision(for: pluginId)
        lastCommittedAuthRevisions[pluginKey] = session.state == .authenticated ? revision : nil
        PlatformSessionLiveParseBridge.syncSessionToLiveParse(
            session,
            expectedVaultRevision: revision
        )
        NotificationCenter.default.post(name: .platformSessionMetadataDidChange, object: pluginId)
    }

    public func clearSession(pluginId: String) async {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        renewalCooldowns.removeValue(forKey: pluginKey)
        lastCommittedAuthRevisions.removeValue(forKey: pluginKey)
        renewalInFlightTasks[pluginKey]?.cancel()
        invalidateLoginAttempts(pluginId: pluginId)
        store.clearSession(for: pluginId)
        metadataRevisions.recordMutation(pluginId: pluginId)
        LiveParsePlatformSessionVault.clear(platformId: pluginId)
        PlatformSessionLiveParseBridge.clearForPlatform(
            pluginId: pluginId,
            expectedVaultRevision: LiveParsePlatformSessionVault.revision(for: pluginId)
        )
        NotificationCenter.default.post(name: .platformSessionMetadataDidChange, object: pluginId)
        #if os(iOS) || os(macOS)
        if managesWebLoginData { await Self.clearWebLoginData(pluginId: pluginId) }
        #endif
        let snapshot = pluginId
        Task { @MainActor in
            let id = PluginConsoleService.shared.log(tag: "Credential", method: "logout", status: .loading)
            PluginConsoleService.shared.updateRequest(id: id, body: "pluginId: \(snapshot)")
            PluginConsoleService.shared.updateStatus(
                id: id,
                status: .success,
                responseBody: "已清除本地会话与共享凭证池"
            )
        }
    }

    private func beginLoginAttempt(pluginId: String) -> LoginAttemptToken {
        let canonical = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        let pluginKey = canonical.isEmpty
            ? pluginId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : canonical
        let generation = (loginAttemptGenerations[pluginKey] ?? 0) &+ 1
        loginAttemptGenerations[pluginKey] = generation
        let baseline = activeLoginAttempts[pluginKey]?.previousVaultSession
            ?? LiveParsePlatformSessionVault.session(for: pluginKey)
        let token = LoginAttemptToken(
            pluginKey: pluginKey,
            generation: generation,
            previousVaultSession: baseline
        )
        activeLoginAttempts[pluginKey] = token
        return token
    }

    private func isCurrentLoginAttempt(_ token: LoginAttemptToken) -> Bool {
        activeLoginAttempts[token.pluginKey]?.generation == token.generation
    }

    private func restoreVaultSession(for token: LoginAttemptToken) {
        guard isCurrentLoginAttempt(token) else { return }
        LiveParsePlatformSessionVault.restore(
            platformId: token.pluginKey,
            session: token.previousVaultSession
        )
    }

    private func finishLoginAttemptIfCurrent(_ token: LoginAttemptToken) {
        guard isCurrentLoginAttempt(token) else { return }
        activeLoginAttempts.removeValue(forKey: token.pluginKey)
    }

    private func restoreAndFinishLoginAttemptIfCurrent(
        _ token: LoginAttemptToken,
        shouldRestore: Bool
    ) {
        guard isCurrentLoginAttempt(token) else { return }
        if shouldRestore {
            restoreVaultSession(for: token)
        }
        activeLoginAttempts.removeValue(forKey: token.pluginKey)
    }

    private func invalidateLoginAttempts(pluginId: String) {
        let canonical = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        let pluginKey = canonical.isEmpty
            ? pluginId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : canonical
        loginAttemptGenerations[pluginKey] = (loginAttemptGenerations[pluginKey] ?? 0) &+ 1
        activeLoginAttempts.removeValue(forKey: pluginKey)
    }

    /// actor 在 await 处可重入；同一插件的凭据校验必须额外串行，避免两个
    /// validateCredential 调用交替覆盖全局 runtime vault。
    private func acquireCredentialOperation(
        for pluginKey: String,
        timeout: Duration? = nil
    ) async throws {
        try Task.checkCancellation()
        if let timeout, timeout <= .zero {
            throw CredentialAcquireError.timedOut
        }
        if credentialOperationOwners.insert(pluginKey).inserted {
            return
        }

        let waiterId = UUID()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CredentialAcquireResult, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: .cancelled)
                    return
                }
                let timeoutTask = timeout.map { timeout in
                    Task { [weak self] in
                        do {
                            try await Task.sleep(for: timeout)
                        } catch {
                            return
                        }
                        await self?.finishCredentialWaiter(
                            pluginKey: pluginKey,
                            waiterId: waiterId,
                            result: .timedOut
                        )
                    }
                }
                credentialOperationWaiters[pluginKey, default: []].append(
                    CredentialOperationWaiter(
                        id: waiterId,
                        continuation: continuation,
                        timeoutTask: timeoutTask
                    )
                )
            }
        } onCancel: {
            Task { [weak self] in
                await self?.finishCredentialWaiter(
                    pluginKey: pluginKey,
                    waiterId: waiterId,
                    result: .cancelled
                )
            }
        }

        switch result {
        case .acquired:
            // Ownership may have been handed over at the same instant the
            // waiter was cancelled. Pass it onward before propagating cancel.
            if Task.isCancelled {
                releaseCredentialOperation(for: pluginKey)
                throw CancellationError()
            }
        case .cancelled:
            throw CancellationError()
        case .timedOut:
            throw CredentialAcquireError.timedOut
        }
    }

    private func finishCredentialWaiter(
        pluginKey: String,
        waiterId: UUID,
        result: CredentialAcquireResult
    ) {
        guard var waiters = credentialOperationWaiters[pluginKey],
              let index = waiters.firstIndex(where: { $0.id == waiterId }) else {
            return
        }
        let waiter = waiters.remove(at: index)
        if waiters.isEmpty {
            credentialOperationWaiters.removeValue(forKey: pluginKey)
        } else {
            credentialOperationWaiters[pluginKey] = waiters
        }
        waiter.timeoutTask?.cancel()
        waiter.continuation.resume(returning: result)
    }

    private func releaseCredentialOperation(for pluginKey: String) {
        if var waiters = credentialOperationWaiters[pluginKey], !waiters.isEmpty {
            let next = waiters.removeFirst()
            if waiters.isEmpty {
                credentialOperationWaiters.removeValue(forKey: pluginKey)
            } else {
                credentialOperationWaiters[pluginKey] = waiters
            }
            // owner 标记保持占用，所有权直接交给下一位等待者。
            next.timeoutTask?.cancel()
            next.continuation.resume(returning: .acquired)
        } else {
            credentialOperationOwners.remove(pluginKey)
        }
    }

    public func renewSessionIfNeeded(pluginId: String, rejectedVaultRevision: String? = nil) async -> Bool {
        await renewSessionIfNeeded(
            pluginId: pluginId, rejectedVaultRevision: rejectedVaultRevision,
            pluginManager: LiveParsePlugins.shared, postMetadataNotification: true
        )
    }

    func renewSessionIfNeeded(
        pluginId: String, rejectedVaultRevision: String?, pluginManager: LiveParsePluginManager,
        postMetadataNotification: Bool
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        if let task = renewalInFlightTasks[pluginKey] {
            return await task.value
        }
        let task = Task {
            do {
                try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(30))
            } catch {
                return false
            }
            defer { releaseCredentialOperation(for: pluginKey) }
            return await renewSessionLocked(
                pluginId: pluginId, rejectedVaultRevision: rejectedVaultRevision,
                pluginManager: pluginManager, postMetadataNotification: postMetadataNotification
            )
        }
        renewalInFlightTasks[pluginKey] = task
        defer { renewalInFlightTasks.removeValue(forKey: pluginKey) }
        return await task.value
    }

    private func renewSessionLocked(
        pluginId: String, rejectedVaultRevision: String?, pluginManager: LiveParsePluginManager,
        postMetadataNotification: Bool
    ) async -> Bool {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        guard !Task.isCancelled, activeLoginAttempts[pluginKey] == nil,
              let session = store.loadSession(for: pluginId),
              let original = session.cookie?.trimmingCharacters(in: .whitespacesAndNewlines),
              !original.isEmpty else { return false }
        if let rejectedVaultRevision, let current = LiveParsePlatformSessionVault.session(for: pluginId),
           current.revision != rejectedVaultRevision, current.cookie == original,
           lastCommittedAuthRevisions[pluginKey] == current.revision,
           session.state == .authenticated { return true }

        let digest = SHA256.hash(data: Data(original.utf8))
        let attemptedAt = now()
        if let cooldown = renewalCooldowns[pluginKey],
           cooldown.cookieDigest == digest, cooldown.retryAfter > attemptedAt { return false }
        renewalCooldowns[pluginKey] = RenewalCooldown(cookieDigest: digest, retryAfter: attemptedAt.addingTimeInterval(300))
        let originalMetadataRevision = metadataRevisions.revision(pluginId: pluginId)

        do {
            let manifest = try pluginManager.resolveManifest(pluginId: pluginId).manifest
            let domains = manifest.hostManagedCredentialDomains
            guard !domains.isEmpty, !LiveParsePluginManager.usesTokenCredentials(manifest) else { return false }
            let renewalStore = LoginTransactionStore()
            let lease = try pluginManager.runtimeLease(pluginId: pluginId, loginTransactionStore: renewalStore)
            let owner = lease.pluginId
            let transactionId = try await renewalStore.begin(pluginId: owner)
            let candidate: (cookie: String, mutated: Bool, absorbedCookieNames: Set<String>)
            let proposedUID: String?
            do {
                (candidate, proposedUID) = try await Self.makeRenewalCandidate(
                    manifest: manifest, pluginManager: pluginManager, lease: lease,
                    store: renewalStore, transactionId: transactionId, originalCookie: original
                )
            } catch {
                try? await renewalStore.discard(pluginId: owner, transactionId: transactionId)
                return false
            }
            guard candidate.mutated, !candidate.cookie.isEmpty, candidate.cookie != original else { return false }

            let uid = Self.sanitizedRenewalUID(proposedUID, original: original, candidate: candidate.cookie) ?? session.uid
            if manifest.auth?.supportsValidation != false {
                guard case .valid = await validateCookie(
                    pluginId: pluginId, cookie: candidate.cookie, uid: uid, useIsolatedCredential: true,
                    runtimeLease: lease, requireExplicitValid: true, pluginManager: pluginManager, timeout: .seconds(15)
                ) else { return false }
            } else {
                guard let signals = manifest.loginFlow?.authSignalCookies,
                      !candidate.absorbedCookieNames.isDisjoint(with: signals) else { return false }
            }

            guard !Task.isCancelled, activeLoginAttempts[pluginKey] == nil,
                  metadataRevisions.revision(pluginId: pluginId) == originalMetadataRevision,
                  store.loadSession(for: pluginId)?.cookie?.trimmingCharacters(in: .whitespacesAndNewlines) == original
            else { return false }

            let renewed = PlatformSession(
                pluginId: session.pluginId, liveType: session.liveType, cookie: candidate.cookie,
                csrf: session.csrf, refreshToken: session.refreshToken, uid: uid,
                expireAt: session.expireAt, source: session.source, state: .authenticated, updatedAt: now()
            )
            try store.saveSession(renewed)
            metadataRevisions.recordMutation(pluginId: pluginId)
            LiveParsePlatformSessionVault.update(platformId: pluginId, cookie: candidate.cookie, uid: uid)
            lastCommittedAuthRevisions[pluginKey] = LiveParsePlatformSessionVault.revision(for: pluginId)
            pluginManager.evict(pluginId: pluginId)
            renewalCooldowns[pluginKey] = RenewalCooldown(
                cookieDigest: SHA256.hash(data: Data(candidate.cookie.utf8)),
                retryAfter: now().addingTimeInterval(60)
            )
            if session.state != .authenticated || postMetadataNotification {
                NotificationCenter.default.post(name: .platformSessionMetadataDidChange, object: pluginId)
            }
            if pluginManager === LiveParsePlugins.shared, PlatformCredentialSyncService.iCloudSyncSettingEnabled {
                Task { _ = await PlatformCredentialSyncService.shared.syncAllToICloud() }
            }
            return true
        } catch {
            return false
        }
    }

    private static func makeRenewalCandidate(
        manifest: LiveParsePluginManifest, pluginManager: LiveParsePluginManager,
        lease: LiveParsePluginRuntimeLease, store: LoginTransactionStore,
        transactionId: String, originalCookie: String
    ) async throws -> ((cookie: String, mutated: Bool, absorbedCookieNames: Set<String>), String?) {
        let owner = lease.pluginId
        let domains = lease.credentialDomains
        try await store.seedPersistedSessionHeader(
            pluginId: owner, transactionId: transactionId, cookieHeader: originalCookie, domains: domains
        )
        let refresh = try await withThrowingTaskGroup(of: LiveParsePluginManager.CredentialRefreshResult.self) { group in
            group.addTask { try await pluginManager.callOptionalRefreshCredential(using: lease, transactionId: transactionId) }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next() ?? .expired
        }
        let needsProbe: Bool
        var uid: String?
        switch refresh {
        case .expired: throw LoginTransactionError.expired
        case .notImplemented, .unsupported: needsProbe = true
        case .completed(let refreshedUID):
            uid = refreshedUID
            needsProbe = try await !store.hasRenewalResponseCookies(pluginId: owner, transactionId: transactionId)
        }
        if needsProbe, let flow = manifest.loginFlow, let url = URL(string: flow.loginURL),
           isAllowedManagedCredentialTransport(url),
           isManifestManagedCredentialDestination(url, credentialDomains: domains) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.timeoutIntervalForResource = 15
            configuration.protocolClasses = pluginManager.session.configuration.protocolClasses
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            try await JSRuntime.performSilentSSORedirectProbe(
                url: url, userAgent: flow.userAgent, session: session, pluginId: owner,
                transactionId: transactionId, store: store, credentialDomains: domains
            )
        }
        let candidate = try await store.promoteRenewal(
            pluginId: owner, transactionId: transactionId, preferredDomains: domains
        )
        return (candidate, uid)
    }

    private static func sanitizedRenewalUID(_ uid: String?, original: String, candidate: String) -> String? {
        guard let uid else { return nil }
        let values = Array(LiveParsePlatformSessionVault.cookieValues(in: original).values)
            + Array(LiveParsePlatformSessionVault.cookieValues(in: candidate).values)
        return values.contains { !$0.isEmpty && (uid.contains($0) || $0.contains(uid)) } ? nil : uid
    }

    public func validateSession(pluginId: String) async -> PlatformSessionValidationResult {
        await validateSession(pluginId: pluginId, pluginManager: LiveParsePlugins.shared)
    }

    func validateSession(
        pluginId: String, pluginManager: LiveParsePluginManager
    ) async -> PlatformSessionValidationResult {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        do {
            try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(30))
        } catch is CancellationError {
            return .networkError("凭据校验已取消")
        } catch {
            return .networkError("凭据校验等待超时")
        }
        defer { releaseCredentialOperation(for: pluginKey) }
        let consoleEntryId = await MainActor.run {
            PluginConsoleService.shared.log(tag: "Credential", method: "validate", status: .loading)
        }
        let consoleStart = Date()
        await MainActor.run {
            PluginConsoleService.shared.updateRequest(id: consoleEntryId, body: "pluginId: \(pluginId)")
        }
        guard let session = getSession(pluginId: pluginId),
              let cookie = session.cookie,
              !cookie.isEmpty else {
            await Self.finishCredentialEntry(
                id: consoleEntryId,
                start: consoleStart,
                status: .error,
                errorMessage: "本地无有效会话"
            )
            return .invalid(reason: "Cookie 为空")
        }

        var result = await validateCookie(
            pluginId: pluginId,
            cookie: cookie,
            uid: session.uid,
            useIsolatedCredential: false,
            runtimeLease: nil,
            requireExplicitValid: false,
            pluginManager: pluginManager,
            timeout: .seconds(30)
        )
        if case .expired = result, await renewSessionLocked(
            pluginId: pluginId, rejectedVaultRevision: nil,
            pluginManager: pluginManager, postMetadataNotification: true
        ) {
            result = .valid
        }
        let summary = Self.credentialDescription(for: result)
        let consoleStatus: PluginConsoleEntryStatus
        switch result {
        case .valid, .expired:
            consoleStatus = .success
        case .invalid, .networkError:
            consoleStatus = .error
        }
        await Self.finishCredentialEntry(
            id: consoleEntryId,
            start: consoleStart,
            status: consoleStatus,
            responseBody: consoleStatus == .success ? summary : nil,
            errorMessage: consoleStatus == .error ? summary : nil
        )
        return result
    }

    private static func credentialDescription(for result: PlatformSessionValidationResult) -> String {
        switch result {
        case .valid:
            return "valid"
        case .expired:
            return "expired"
        case .invalid:
            return "invalid"
        case .networkError:
            return "networkError"
        }
    }

    private static func finishCredentialEntry(
        id: UUID,
        start: Date,
        status: PluginConsoleEntryStatus,
        responseBody: String? = nil,
        errorMessage: String? = nil
    ) async {
        let duration = Date().timeIntervalSince(start)
        await MainActor.run {
            PluginConsoleService.shared.updateStatus(
                id: id,
                status: status,
                duration: duration,
                responseBody: responseBody,
                errorMessage: errorMessage
            )
        }
    }

    /// 返回所有已持久化会话（按 pluginId 去重后的最新版本）。
    public func allSessions() -> [PlatformSession] {
        store.loadAllSessions()
    }

    /// 调用插件 `validateCredential`，返回完整的 CredentialStatus（含 userId / userName / message / state）。
    /// 与 `validateSession` 的区别：后者把插件返回值归一化成 valid/expired/invalid/networkError，丢掉 userName。
    /// UI 需要展示昵称时用这个。
    public func fetchCredentialStatus(pluginId: String) async -> CredentialStatus? {
        await fetchCredentialStatus(pluginId: pluginId, pluginManager: LiveParsePlugins.shared)
    }

    func fetchCredentialStatus(pluginId: String, pluginManager: LiveParsePluginManager) async -> CredentialStatus? {
        let pluginKey = LiveParsePlatformSessionVault.canonicalPlatformId(pluginId)
        do {
            try await acquireCredentialOperation(for: pluginKey, timeout: .seconds(5))
        } catch {
            return nil
        }
        defer { releaseCredentialOperation(for: pluginKey) }
        guard let session = getSession(pluginId: pluginId),
              let cookie = session.cookie,
              !cookie.isEmpty else {
            return nil
        }

        LiveParsePlatformSessionVault.update(platformId: pluginId, cookie: cookie, uid: session.uid)

        let status = await Self.fetchCredentialStatusFromPlugin(pluginId: pluginId, pluginManager: pluginManager)
        if status?.state.lowercased() == "expired", await renewSessionLocked(
            pluginId: pluginId, rejectedVaultRevision: nil,
            pluginManager: pluginManager, postMetadataNotification: true
        ) {
            return await Self.fetchCredentialStatusFromPlugin(pluginId: pluginId, pluginManager: pluginManager)
        }
        return status
    }

    private static func fetchCredentialStatusFromPlugin(
        pluginId: String, pluginManager: LiveParsePluginManager
    ) async -> CredentialStatus? {
        await withTaskGroup(of: CredentialStatus?.self) { group in
            group.addTask {
                try? await pluginManager.callDecodable(
                    pluginId: pluginId, function: "validateCredential", payload: ["credentialAvailable": true]
                )
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // MARK: - 插件驱动的凭证校验

    private func validateCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        useIsolatedCredential: Bool,
        runtimeLease: LiveParsePluginRuntimeLease?,
        requireExplicitValid: Bool,
        pluginManager: LiveParsePluginManager = LiveParsePlugins.shared
    ) async -> PlatformSessionValidationResult {
        // Validation receives only a capability hint. For an isolated QR
        // candidate, `cookie` is supplied to JSRuntime as native-only state and
        // can be consumed solely by Host.http's protected credential modes.
        let payload: [String: Any] = ["credentialAvailable": true]

        do {
            let status: CredentialStatus
            if useIsolatedCredential {
                status = try await pluginManager.callDecodableUsingIsolatedCredential(
                    pluginId: pluginId,
                    function: "validateCredential",
                    payload: payload,
                    cookie: cookie,
                    uid: uid,
                    runtimeLease: runtimeLease
                )
            } else {
                // This is an already-persisted session. A no-op update keeps
                // its bridge revision stable while making cold-start runtime
                // validation compatible with platform_cookie plugins.
                LiveParsePlatformSessionVault.update(
                    platformId: pluginId,
                    cookie: cookie,
                    uid: uid
                )
                status = try await pluginManager.callDecodable(
                    pluginId: pluginId,
                    function: "validateCredential",
                    payload: payload
                )
            }
            return mapStatus(
                status,
                cookieFallback: cookie,
                requireExplicitValid: requireExplicitValid
            )
        } catch let error as LiveParsePluginError {
            switch error {
            case .pluginNotFound:
                // 插件尚未安装：cookie 暂无法校验，但保留本地会话（下次插件就绪再复验）。
                return requireExplicitValid
                    ? .invalid(reason: "插件不可用，无法明确校验扫码凭据")
                    : .valid
            case .jsException(let message), .invalidReturnValue(let message), .invalidManifest(let message):
                if message.lowercased().contains("network") {
                    return .networkError(requireExplicitValid ? "扫码凭据校验网络失败" : message)
                }
                // JS 未实现 validateCredential / 返回异常：按未知处理，不阻断登录。
                return requireExplicitValid
                    ? .invalid(reason: "插件未明确确认扫码凭据有效")
                    : .valid
            case .standardized(let std):
                switch std.code {
                case .network, .timeout:
                    return .networkError(requireExplicitValid ? "扫码凭据校验网络失败" : std.message)
                case .authRequired:
                    return .expired
                case .blocked:
                    return .invalid(reason: requireExplicitValid ? "扫码凭据校验被平台拒绝" : std.message)
                default:
                    return requireExplicitValid
                        ? .invalid(reason: "插件未明确确认扫码凭据有效")
                        : .valid
                }
            default:
                return .networkError(requireExplicitValid ? "扫码凭据校验失败" : error.localizedDescription)
            }
        } catch {
            return .networkError(requireExplicitValid ? "扫码凭据校验失败" : error.localizedDescription)
        }
    }

    private func validateCookie(
        pluginId: String,
        cookie: String,
        uid: String?,
        useIsolatedCredential: Bool,
        runtimeLease: LiveParsePluginRuntimeLease?,
        requireExplicitValid: Bool,
        pluginManager: LiveParsePluginManager = LiveParsePlugins.shared,
        timeout: Duration
    ) async -> PlatformSessionValidationResult {
        await withTaskGroup(of: PlatformSessionValidationResult.self) { group in
            group.addTask {
                await self.validateCookie(
                    pluginId: pluginId,
                    cookie: cookie,
                    uid: uid,
                    useIsolatedCredential: useIsolatedCredential,
                    runtimeLease: runtimeLease,
                    requireExplicitValid: requireExplicitValid,
                    pluginManager: pluginManager
                )
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return .networkError("扫码凭据校验已取消")
                }
                return .networkError("扫码凭据校验超时")
            }
            let first = await group.next() ?? .networkError("扫码凭据校验失败")
            group.cancelAll()
            return first
        }
    }

    func mapStatus(
        _ status: CredentialStatus,
        cookieFallback: String,
        requireExplicitValid: Bool
    ) -> PlatformSessionValidationResult {
        switch status.state.lowercased() {
        case "valid":
            return .valid
        case "expired":
            return .expired
        case "invalid", "missing", "risk_control":
            return .invalid(reason: requireExplicitValid ? "扫码凭据校验失败" : (status.message ?? status.state))
        case "unknown":
            // 插件无法判定：只要 cookie 非空就暂按有效处理（由上层业务 401 触发再登录）。
            if requireExplicitValid {
                return .invalid(reason: "插件未明确确认扫码凭据有效")
            }
            return cookieFallback.isEmpty ? .invalid(reason: "Cookie 为空") : .valid
        default:
            return requireExplicitValid
                ? .invalid(reason: "插件返回未知凭据状态")
                : .valid
        }
    }
}

// MARK: - SessionStore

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
        guard let resources = Bundle.main.resourceURL?.resolvingSymlinksInPath().standardizedFileURL else { return [:] }
        let pluginsRoot = resources.appendingPathComponent("Plugins", isDirectory: true)
        let fileManager = FileManager.default
        let usesPluginFolder = fileManager.fileExists(atPath: pluginsRoot.path)
        let root = usesPluginFolder ? pluginsRoot : resources
        guard root.resolvingSymlinksInPath().path == root.path,
              let files = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                 options: [.skipsHiddenFiles]) else { return [:] }

        var migrations: [String: [ManifestSessionMigration]] = [:]
        for case let url as URL in files {
            let name = url.lastPathComponent
            guard usesPluginFolder ? name == "manifest.json"
                    : name.hasPrefix("lp_plugin_") && name.hasSuffix("_manifest.json"),
                  url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let manifest = try? LiveParsePluginManifest.load(from: url),
                  let migration = manifest.sessionMigration else { continue }
            migrations[manifest.pluginId, default: []].append(migration)
        }
        return migrations
    }()
}

extension PlatformSessionManager {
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

protocol SessionSecretBacking: Sendable {
    func read(account: String) -> Data?
    func write(_ data: Data, account: String) throws
    func delete(account: String)
}

private final class SessionStore {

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
        let manifestPluginIds = LiveParseJSPlatformManager.availablePlatforms.map(\.pluginId)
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
