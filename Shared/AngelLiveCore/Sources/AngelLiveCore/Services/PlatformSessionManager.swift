//
//  PlatformSessionManager.swift
//  AngelLiveCore
//
//  Created by Codex on 2026/2/17.
//

import CryptoKit
import Foundation
#if os(iOS) || os(macOS)
import WebKit
#endif

public extension Notification.Name {
    /// The object is a plugin ID. Posted only after a committed session mutation.
    static let platformSessionMetadataDidChange = Notification.Name("AngelLive.platformSessionMetadataDidChange")
}

public actor PlatformSessionManager {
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

    struct LoginAttemptToken: Sendable {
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

    /// 返回所有已持久化会话（按 pluginId 去重后的最新版本）。
    public func allSessions() -> [PlatformSession] {
        store.loadAllSessions()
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

    public func updateSession(pluginId: String, data: PlatformSessionData) {
        invalidateLoginAttempts(pluginId: pluginId)
        do {
            try persistSession(pluginId: pluginId, data: data)
        } catch {
            Logger.error("Failed to persist platform session: \(pluginId)", category: .plugin)
        }
    }

    func persistSession(pluginId: String, data: PlatformSessionData) throws {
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
            await PluginConsoleService.shared.updateRequestAsync(id: id, body: "pluginId: \(snapshot)")
            await PluginConsoleService.shared.updateStatusAsync(
                id: id,
                status: .success,
                responseBody: "已清除本地会话与共享凭证池"
            )
        }
    }

    func beginLoginAttempt(pluginId: String) -> LoginAttemptToken {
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

    func isCurrentLoginAttempt(_ token: LoginAttemptToken) -> Bool {
        activeLoginAttempts[token.pluginKey]?.generation == token.generation
    }

    func restoreVaultSession(for token: LoginAttemptToken) {
        guard isCurrentLoginAttempt(token) else { return }
        LiveParsePlatformSessionVault.restore(
            platformId: token.pluginKey,
            session: token.previousVaultSession
        )
    }

    func finishLoginAttemptIfCurrent(_ token: LoginAttemptToken) {
        guard isCurrentLoginAttempt(token) else { return }
        activeLoginAttempts.removeValue(forKey: token.pluginKey)
    }

    func restoreAndFinishLoginAttemptIfCurrent(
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
    func acquireCredentialOperation(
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

    func releaseCredentialOperation(for pluginKey: String) {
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

    func renewSessionLocked(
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
            let lease = try await pluginManager.makeRuntimeLease(pluginId: pluginId, loginTransactionStore: renewalStore)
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
        let refresh = try await AsyncDeadline.run(
            timeout: .seconds(15),
            timeoutError: URLError(.timedOut)
        ) {
            try await pluginManager.callOptionalRefreshCredential(using: lease, transactionId: transactionId)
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
}
