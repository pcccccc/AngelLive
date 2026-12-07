import Foundation

enum LoginChallengeConsoleOperation: Sendable {
    case create
    case poll
    case submitVerification
    case resendVerification
    case push
    case cancel
}

enum SensitivePluginConsolePolicy: Sendable {
    case omitted
    case loginChallenge(LoginChallengeConsoleOperation)
}

final class LiveParsePluginVersionLeaseToken: @unchecked Sendable {
    let pluginId: String
    let version: String

    init(pluginId: String, version: String) {
        self.pluginId = pluginId
        self.version = version
        LiveParsePluginVersionLeaseRegistry.retain(pluginId: pluginId, version: version)
    }

    deinit {
        LiveParsePluginVersionLeaseRegistry.release(pluginId: pluginId, version: version)
    }
}

final class LiveParsePluginRuntimeLeaseToken: @unchecked Sendable {
    let runtime: JSRuntime
    init(runtime: JSRuntime) { self.runtime = runtime }
    deinit { runtime.invalidateOwnedResources() }
}

enum LiveParsePluginVersionLeaseRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [String: [String: Int]] = [:]

    static func retain(pluginId: String, version: String) {
        lock.withLock {
            counts[pluginId, default: [:]][version, default: 0] += 1
        }
    }

    static func release(pluginId: String, version: String) {
        lock.withLock {
            guard var versions = counts[pluginId], let count = versions[version] else { return }
            if count <= 1 {
                versions.removeValue(forKey: version)
            } else {
                versions[version] = count - 1
            }
            if versions.isEmpty {
                counts.removeValue(forKey: pluginId)
            } else {
                counts[pluginId] = versions
            }
        }
    }

    static func protectedVersions(pluginId: String) -> Set<String> {
        lock.withLock {
            guard let versions = counts[pluginId] else { return [] }
            return Set(versions.keys)
        }
    }
}

struct LiveParsePluginRuntimeLease: Sendable {
    let pluginId: String
    let version: String
    let credentialDomains: [String]
    let credentialKinds: Set<String>
    fileprivate let plugin: LiveParseLoadedPlugin
    fileprivate let versionLeaseToken: LiveParsePluginVersionLeaseToken
    fileprivate let runtimeLeaseToken: LiveParsePluginRuntimeLeaseToken
}

public struct LiveParseResolvedManifest: Sendable {
    public let manifest: LiveParsePluginManifest
    public let rootDirectory: URL
    public let location: LiveParseLoadedPlugin.Location
    public let manifestURL: URL?

    fileprivate init(_ plugin: LiveParseLoadedPlugin) {
        manifest = plugin.manifest
        rootDirectory = plugin.rootDirectory
        location = plugin.location
        manifestURL = plugin.manifestURL
    }

    fileprivate init(manifest: LiveParsePluginManifest, rootDirectory: URL, location: LiveParseLoadedPlugin.Location, manifestURL: URL?) {
        self.manifest = manifest
        self.rootDirectory = rootDirectory
        self.location = location
        self.manifestURL = manifestURL
    }
}

public final class LiveParsePluginManager: @unchecked Sendable {
    public typealias LogHandler = JSRuntime.LogHandler

    public let storage: LiveParsePluginStorage
    public let bundle: Bundle
    public let session: URLSession
    let apiTokenVault: PlatformAPITokenVault
    private let injectedSessionManager: PlatformSessionManager?
    var hostSessionManager: PlatformSessionManager? {
        injectedSessionManager ?? (self === LiveParsePlugins.shared ? .shared : nil)
    }

    private var slidingCookieRotation: JSRuntime.SlidingCookieRotation? {
        guard let manager = hostSessionManager else { return nil }
        return { await manager.persistSlidingCookieRotation(
            pluginId: $0, expectedRevision: $1, updates: $2, removals: $3
        ) }
    }
    var deviceAuth: PlatformDeviceAuthCoordinator { apiTokenVault.deviceAuth }

    private let logHandler: LogHandler?
    private let lock = NSLock()
    private var loadedPlugins: [String: LiveParseLoadedPlugin] = [:]
    // Metadata shares the runtime selection lock and contains no JS objects.
    private var resolvedManifests: [String: (stateRevision: UInt, storageRevision: UInt64, value: LiveParseResolvedManifest)] = [:]
    private var state: LiveParsePluginState
    private var stateRevision: UInt = 0

    public convenience init(bundle: Bundle? = nil, session: URLSession = .shared, logHandler: LogHandler? = nil) throws {
        try self.init(storage: LiveParsePluginStorage(), bundle: bundle, session: session, logHandler: logHandler)
    }

    public convenience init(storage: LiveParsePluginStorage, bundle: Bundle? = nil, session: URLSession = .shared, logHandler: LogHandler? = nil) {
        self.init(storage: storage, bundle: bundle, session: session, logHandler: logHandler, apiTokenVault: .shared)
    }

    init(
        storage: LiveParsePluginStorage, bundle: Bundle? = nil, session: URLSession = .shared,
        logHandler: LogHandler? = nil, apiTokenVault: PlatformAPITokenVault = .shared,
        sessionManager: PlatformSessionManager? = nil
    ) {
        self.storage = storage
        self.bundle = bundle ?? .main
        self.session = session
        self.apiTokenVault = apiTokenVault
        self.injectedSessionManager = sessionManager
        self.logHandler = logHandler
        self.state = storage.loadState()
    }

    public func reload() throws {
        try storage.ensureDirectories()
        lock.lock()
        // 与 pin/unpin 的 state 写入使用同一临界区；否则锁外旧快照可能
        // 在一次 pin 完成后反向覆盖内存中的新选择。
        state = storage.loadState()
        stateRevision &+= 1
        let retired = Array(loadedPlugins.values)
        loadedPlugins.removeAll()
        resolvedManifests.removeAll()
        LiveParsePluginStorage.bumpMutationRevision()
        lock.unlock()
        retired.forEach { $0.runtime.invalidateOwnedResources() }
    }

    public func pin(pluginId: String, version: String) throws {
        let retired = try lock.withLock { () -> [LiveParseLoadedPlugin] in
            state = try storage.setPinnedVersion(pluginId: pluginId, version: version)
            stateRevision &+= 1
            resolvedManifests.removeValue(forKey: pluginId)
            return loadedPlugins.removeValue(forKey: pluginId).map { [$0] } ?? []
        }
        retired.forEach { $0.runtime.invalidateOwnedResources() }
    }

    public func unpin(pluginId: String) throws {
        let retired = try lock.withLock { () -> [LiveParseLoadedPlugin] in
            state = try storage.setPinnedVersion(pluginId: pluginId, version: nil)
            stateRevision &+= 1
            resolvedManifests.removeValue(forKey: pluginId)
            return loadedPlugins.removeValue(forKey: pluginId).map { [$0] } ?? []
        }
        retired.forEach { $0.runtime.invalidateOwnedResources() }
    }

    public func setLastGoodVersion(
        pluginId: String,
        version: String?,
        sourceURL: String? = nil,
        approvedLoginRequired: Bool? = nil,
        approvedCredentialDomains: [String]? = nil
    ) throws {
        let retired = try lock.withLock { () -> LiveParseLoadedPlugin? in
            state = try storage.setLastGoodVersion(
                pluginId: pluginId, version: version, sourceURL: sourceURL,
                approvedLoginRequired: approvedLoginRequired, approvedCredentialDomains: approvedCredentialDomains
            )
            stateRevision &+= 1
            resolvedManifests.removeValue(forKey: pluginId)
            return loadedPlugins.removeValue(forKey: pluginId)
        }
        retired?.runtime.invalidateOwnedResources()
    }

    public func evict(pluginId: String) {
        let retired = lock.withLock {
            resolvedManifests.removeValue(forKey: pluginId)
            return loadedPlugins.removeValue(forKey: pluginId)
        }
        retired?.runtime.invalidateOwnedResources()
    }

    /// Evict only the runtime that produced a cancelled sensitive call. A
    /// replacement may already have won the cache lease and must not be lost.
    private func evict(pluginId: String, ifRuntime runtime: JSRuntime) {
        let retired = lock.withLock { () -> LiveParseLoadedPlugin? in
            guard loadedPlugins[pluginId]?.runtime === runtime else { return nil }
            resolvedManifests.removeValue(forKey: pluginId)
            return loadedPlugins.removeValue(forKey: pluginId)
        }
        retired?.runtime.invalidateOwnedResources()
    }

    public func invalidateHTTPFailureCaches() async {
        let plugins = lock.withLock { Array(loadedPlugins.values) }
        for plugin in plugins {
            await plugin.runtime.invalidateHTTPFailureCache()
        }
    }

    public func resolveManifest(pluginId: String) throws -> LiveParseResolvedManifest {
        while true {
            lock.lock()
            let revision = stateRevision
            let storageRevision = LiveParsePluginStorage.currentMutationRevision
            if let existing = loadedPlugins[pluginId] {
                lock.unlock()
                return LiveParseResolvedManifest(existing)
            }
            if let cached = resolvedManifests[pluginId],
               cached.stateRevision == revision, cached.storageRevision == storageRevision {
                lock.unlock()
                return cached.value
            }
            let record = state.plugins[pluginId]
            lock.unlock()

            let result = Result {
                let candidate = try selectEnabledCandidate(pluginId: pluginId, record: record)
                return LiveParseResolvedManifest(
                    manifest: candidate.manifest, rootDirectory: candidate.rootDirectory,
                    location: candidate.location, manifestURL: candidate.manifestURL
                )
            }
            let selected = try lock.withLock { () -> LiveParseResolvedManifest? in
                if let winner = loadedPlugins[pluginId] { return LiveParseResolvedManifest(winner) }
                guard revision == stateRevision,
                      storageRevision == LiveParsePluginStorage.currentMutationRevision else { return nil }
                let manifest = try result.get()
                resolvedManifests[pluginId] = (revision, storageRevision, manifest)
                return manifest
            }
            if let selected { return selected }
        }
    }

    /// Disabled plugins retain their installation and permission history. Reading
    /// their manifest for an update must neither enable nor execute the plugin.
    func manifestForUpdate(pluginId: String, record: LiveParsePluginState.PluginRecord?) throws -> LiveParsePluginManifest {
        if record?.enabled == false {
            return try selectBestCandidate(pluginId: pluginId, pinnedVersion: record?.pinnedVersion, lastGood: record?.lastGoodVersion).manifest
        }
        return try resolveManifest(pluginId: pluginId).manifest
    }

    private func selectEnabledCandidate(pluginId: String, record: LiveParsePluginState.PluginRecord?) throws -> Candidate {
        if record?.enabled == false {
            throw LiveParsePluginError.pluginNotFound("\(pluginId) (disabled)")
        }
        return try selectBestCandidate(pluginId: pluginId, pinnedVersion: record?.pinnedVersion, lastGood: record?.lastGoodVersion)
    }

    public func resolve(pluginId: String) throws -> LiveParseLoadedPlugin {
        while true {
            let snapshot: (record: LiveParsePluginState.PluginRecord?, revision: UInt)
            lock.lock()
            if let existing = loadedPlugins[pluginId] {
                lock.unlock()
                return existing
            }
            snapshot = (state.plugins[pluginId], stateRevision)
            lock.unlock()

            let selected = try selectEnabledCandidate(pluginId: pluginId, record: snapshot.record)
            let plugin = LiveParseLoadedPlugin(
                manifest: selected.manifest,
                rootDirectory: selected.rootDirectory,
                location: selected.location,
                runtime: JSRuntime(
                    pluginId: selected.manifest.pluginId,
                    session: session,
                    nativeStream: selected.manifest.nativeStream,
                    loginTransactionStore: .shared,
                    credentialDomains: selected.manifest.hostManagedCredentialDomains,
                    platformSessionOverride: nil,
                    logHandler: logHandler,
                    onSlidingCookieRotation: slidingCookieRotation
                ),
                manifestURL: selected.manifestURL
            )

            // 首次并发 resolve 可能同时完成候选选择。只允许一个 runtime 赢得
            // cache lease；若期间 state 改变则丢弃旧候选并按新快照重选。
            lock.lock()
            if let winner = loadedPlugins[pluginId] {
                lock.unlock()
                return winner
            }
            guard snapshot.revision == stateRevision else {
                lock.unlock()
                continue
            }
            loadedPlugins[pluginId] = plugin
            lock.unlock()
            return plugin
        }
    }

    public func load(pluginId: String) async throws {
        let plugin = try resolve(pluginId: pluginId)
        try await plugin.load()
    }

    func runtimeLease(
        pluginId: String, loginTransactionStore: LoginTransactionStore = .shared
    ) throws -> LiveParsePluginRuntimeLease {
        let selected = try resolve(pluginId: pluginId)
        let plugin = LiveParseLoadedPlugin(
            manifest: selected.manifest,
            rootDirectory: selected.rootDirectory,
            location: selected.location,
            runtime: JSRuntime(
                pluginId: selected.manifest.pluginId,
                session: session,
                nativeStream: selected.manifest.nativeStream,
                loginTransactionStore: loginTransactionStore,
                credentialDomains: selected.manifest.hostManagedCredentialDomains,
                platformSessionOverride: loginTransactionStore === LoginTransactionStore.shared
                    ? nil : .init(cookie: "", uid: nil, updatedAt: .now),
                logHandler: logHandler,
                isolatesRenewalCredentials: loginTransactionStore !== LoginTransactionStore.shared
            )
        )
        return LiveParsePluginRuntimeLease(
            pluginId: plugin.manifest.pluginId,
            version: plugin.manifest.version,
            credentialDomains: plugin.manifest.hostManagedCredentialDomains,
            credentialKinds: Set(plugin.manifest.auth?.credentialKinds ?? []),
            plugin: plugin,
            versionLeaseToken: LiveParsePluginVersionLeaseToken(
                pluginId: plugin.manifest.pluginId,
                version: plugin.manifest.version
            ),
            runtimeLeaseToken: LiveParsePluginRuntimeLeaseToken(runtime: plugin.runtime)
        )
    }

    func cookieSessionManager(for pluginId: String, function: String) -> PlatformSessionManager? {
        guard let manager = hostSessionManager, !Self.isCredentialManagementFunction(function),
              let manifest = try? resolveManifest(pluginId: pluginId).manifest,
              !Self.usesTokenCredentials(manifest) else { return nil }
        if let hooks = manifest.loginChallenge?.functions,
           [hooks.create, hooks.poll, hooks.cancel, hooks.submitVerification, hooks.resendVerification, hooks.push]
            .contains(function) { return nil }
        return manager
    }

    static func usesTokenCredentials(_ manifest: LiveParsePluginManifest) -> Bool {
        manifest.auth?.credentialKinds?.contains {
            ["token", "client_credentials", "oauth_device_code"].contains($0)
        } == true
    }

    private static func isCredentialManagementFunction(_ function: String) -> Bool {
        switch function.lowercased() {
        case "setcookie", "clearcookie", "setcredential", "clearcredential", "validatecredential",
             "getcredentialstatus", "refreshcredential", "startdevicelogin", "polldevicelogin",
             "canceldevicelogin", "refreshdevicecredential", "resetdeviceauth",
             "createloginchallenge", "pollloginchallenge", "cancelloginchallenge",
             "submitloginchallengeverification", "resendloginchallengeverification", "onloginchallengepush":
            return true
        default:
            return false
        }
    }

    enum CredentialRefreshResult: Sendable {
        case notImplemented, expired, unsupported, completed(uid: String?)
    }

    func callOptionalRefreshCredential(
        using lease: LiveParsePluginRuntimeLease, transactionId: String
    ) async throws -> CredentialRefreshResult {
        #if os(iOS)
        let platform = LoginChallengeHostPlatform.iOS
        #elseif os(tvOS)
        let platform = LoginChallengeHostPlatform.tvOS
        #else
        let platform = LoginChallengeHostPlatform.macOS
        #endif
        do {
            let result = try await performCall(
                pluginId: lease.pluginId, function: "refreshCredential",
                payload: ["transactionId": transactionId, "platform": platform.rawValue],
                sensitive: true, sensitiveConsolePolicy: .omitted, hostManagesCredentialVault: true,
                isolatedPlatformSession: nil, runtimeLease: lease
            ) as? [String: Any]
            switch (result?["state"] as? String)?.lowercased() {
            case "expired": return .expired
            case "unsupported": return .unsupported
            default:
                let uid = (result?["uid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return .completed(uid: uid.flatMap { !$0.isEmpty && $0.count <= 256 ? $0 : nil })
            }
        } catch LiveParsePluginError.invalidReturnValue(let message) where message.contains("Missing function") {
            return .notImplemented
        } catch LiveParsePluginError.standardized(let error) where error.code == .authRequired {
            return .expired
        }
    }

    public func call(
        pluginId: String,
        function: String,
        payload: [String: Any] = [:],
        sensitive: Bool = false,
        hostManagesCredentialVault: Bool = false
    ) async throws -> Any {
        let deviceSnapshot: PlatformAPITokenVault.Snapshot?
        if await apiTokenVault.isEnabled, APITokenCallPolicy.functions.contains(function),
           try resolve(pluginId: pluginId).manifest.auth?.credentialKinds?.contains("oauth_device_code") == true,
           try await apiTokenVault.record(pluginId: pluginId)?.deviceCredential != nil {
            deviceSnapshot = try await deviceAuth.ensure(pluginId: pluginId, manager: self)
        } else { deviceSnapshot = nil }

        let cookieManager = cookieSessionManager(for: pluginId, function: function)
        await cookieManager?.ensureHydratedToRuntime(pluginId: pluginId)
        let before = cookieManager == nil ? nil : LiveParsePlatformSessionVault.session(for: pluginId)
        do {
            return try await performCall(
            pluginId: pluginId,
            function: function,
            payload: payload,
            sensitive: sensitive,
            sensitiveConsolePolicy: .omitted,
            hostManagesCredentialVault: hostManagesCredentialVault,
            isolatedPlatformSession: nil,
            runtimeLease: nil
        )
        } catch {
            if let cookieManager, let before, !before.cookie.isEmpty,
               case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired,
               await cookieManager.renewSessionIfNeeded(
                   pluginId: pluginId, rejectedVaultRevision: before.revision,
                   pluginManager: self, postMetadataNotification: true
               ) {
                try Task.checkCancellation()
                return try await performCall(
                    pluginId: pluginId, function: function, payload: payload, sensitive: sensitive,
                    sensitiveConsolePolicy: .omitted, hostManagesCredentialVault: hostManagesCredentialVault,
                    isolatedPlatformSession: nil, runtimeLease: nil
                )
            }
            guard let deviceSnapshot, let credential = deviceSnapshot.record?.deviceCredential,
                  case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired else { throw error }
            if PlatformDeviceAuthCoordinator.isReauth(error) {
                try await deviceAuth.reject(pluginId: pluginId, generation: deviceSnapshot.generation, manager: self)
                throw error
            }
            try await apiTokenVault.check(pluginId: pluginId, generation: deviceSnapshot.generation)
            _ = try await deviceAuth.ensure(pluginId: pluginId, manager: self, rejectedToken: credential.accessToken)
            do {
                return try await performCall(pluginId: pluginId, function: function, payload: payload,
                    sensitive: true, sensitiveConsolePolicy: .omitted, hostManagesCredentialVault: hostManagesCredentialVault,
                    isolatedPlatformSession: nil, runtimeLease: nil)
            } catch {
                if case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired {
                    try await deviceAuth.reject(pluginId: pluginId, generation: deviceSnapshot.generation, manager: self)
                }
                throw error
            }
        }
    }

    private func performCall(
        pluginId: String,
        function: String,
        payload: [String: Any],
        sensitive: Bool,
        sensitiveConsolePolicy: SensitivePluginConsolePolicy,
        hostManagesCredentialVault: Bool,
        isolatedPlatformSession: LiveParsePlatformSession?,
        runtimeLease: LiveParsePluginRuntimeLease?
    ) async throws -> Any {
        if function == "setCookie" || function == "setCredential" {
            let (cookie, uid): (String, String?)
            if function == "setCredential" {
                (cookie, uid) = extractCredentialCookie(from: payload)
            } else {
                cookie = (payload["cookie"] as? String) ?? ""
                uid = payload["uid"] as? String
            }
            if !hostManagesCredentialVault {
                LiveParsePlatformSessionVault.update(platformId: pluginId, cookie: cookie, uid: uid)
                evict(pluginId: pluginId)
            }
            return ["ok": true, "managedByHost": true, "hasCookie": !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty]
        }
        if function == "clearCookie" || function == "clearCredential" {
            if !hostManagesCredentialVault {
                LiveParsePlatformSessionVault.clear(platformId: pluginId)
                evict(pluginId: pluginId)
            }
            return ["ok": true, "managedByHost": true, "hasCookie": false]
        }

        if runtimeLease == nil, isolatedPlatformSession == nil,
           LiveParsePlatformSessionVault.session(for: pluginId) == nil {
            await hostSessionManager?.ensureHydratedToRuntime(pluginId: pluginId)
            try Task.checkCancellation()
        }
        var payload = payload
        let selectedPlugin = try runtimeLease?.plugin ?? resolve(pluginId: pluginId)
        let isVodEntryPoint = VodProtocol.entryPoints.contains(function)
        if isVodEntryPoint, !VodPluginPolicy.isSupported(selectedPlugin) {
            throw VodCatalogError.unsupportedPlugin
        }
        let requiresCacheRuntimeGate = runtimeLease == nil && isolatedPlatformSession == nil
        let tokenPlugin = Self.usesTokenCredentials(selectedPlugin.manifest)
        let tokenFeatureEnabled = await apiTokenVault.isEnabled
        let tokenEnabled = tokenPlugin && (isolatedPlatformSession != nil || tokenFeatureEnabled)
        var tokenSnapshot: PlatformAPITokenVault.Snapshot?
        if tokenEnabled, isolatedPlatformSession == nil {
            // Callers cannot override committed API credentials or send them to playback/danmaku.
            payload.removeValue(forKey: "apiToken")
            payload.removeValue(forKey: "clientId")
            payload.removeValue(forKey: "clientSecret")
            payload.removeValue(forKey: "credentialKind")
            payload.removeValue(forKey: "userId")
            payload.removeValue(forKey: "refreshToken")
            payload.removeValue(forKey: "accessToken")
            payload.removeValue(forKey: "credential")
            if APITokenCallPolicy.functions.contains(function) {
                let snapshot = try await apiTokenVault.snapshot(pluginId: pluginId)
                tokenSnapshot = snapshot
                if let record = snapshot.record {
                    for (key, value) in record.payload { payload[key] = value }
                }
            } else {
                tokenSnapshot = await apiTokenVault.generationSnapshot(pluginId: pluginId)
            }
        }

        // 开发者控制台关闭时完全跳过记录。收藏批量刷新会并发调用上百次，
        // 即使 UI 不展示，无条件写 @Observable entries 仍会造成主 actor 压力。
        let sensitivePluginCall = sensitive || isVodEntryPoint
            || tokenEnabled
            || Self.isSensitivePluginFunction(function)
            || Self.containsSensitiveConsoleValue(payload)
        let console = PluginConsoleService.shared
        let consoleEntryId: UUID?
        let consoleInvocationContext: PluginConsoleInvocationContext?
        let consoleEntryKind = Self.consoleEntryKind(function: function)
        let invocationTimestamp = Date()
        let invocationDiagnosticSessionID = console.diagnosticSessionID
        if console.isEnabled {
            // 敏感调用默认整段省略；登录挑战只输出宿主定义的字段白名单摘要。
            // 绝不对任意插件 JSON 做“猜测式”放行。
            let payloadStr: String
            if sensitivePluginCall {
                payloadStr = Self.sensitiveRequestSummary(
                    policy: sensitiveConsolePolicy,
                    payload: payload
                )
            } else {
                let consolePayload = Self.redactedLoginTransactionConsoleValue(payload)
                payloadStr = (try? String(
                    data: JSONSerialization.data(withJSONObject: consolePayload),
                    encoding: .utf8
                )) ?? "{}"
            }
            let entryId = await console.log(
                tag: pluginId,
                method: function,
                kind: consoleEntryKind,
                timestamp: invocationTimestamp,
                pluginVersion: selectedPlugin.manifest.version,
                diagnosticSessionID: invocationDiagnosticSessionID,
                operationID: SupportDiagnosticContext.operationID,
                captureCurrentDiagnosticSession: false
            )
            consoleEntryId = entryId
            consoleInvocationContext = await console.invocationContext(for: entryId)
            let recordedPayload = consoleEntryKind == .highFrequency
                    && consoleInvocationContext?.diagnosticSessionID != nil
                ? Self.highFrequencyRequestSummary(function: function, payload: payload)
                : payloadStr
            await console.updateRequest(id: entryId, body: recordedPayload)
        } else {
            consoleEntryId = nil
            consoleInvocationContext = nil
        }
        let startTime = CFAbsoluteTimeGetCurrent()

        do {
            if let runtimeLease, runtimeLease.pluginId != pluginId {
                throw LiveParsePluginError.pluginNotFound(
                    "Runtime lease owner mismatch for \(pluginId)"
                )
            }

            let selected = selectedPlugin
            if requiresCacheRuntimeGate,
               !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                throw CancellationError()
            }
            let plugin: LiveParseLoadedPlugin
            if let isolatedPlatformSession {
                plugin = LiveParseLoadedPlugin(
                    manifest: selected.manifest,
                    rootDirectory: selected.rootDirectory,
                    location: selected.location,
                    runtime: JSRuntime(
                        pluginId: selected.manifest.pluginId,
                        session: session,
                        nativeStream: selected.manifest.nativeStream,
                        loginTransactionStore: .shared,
                        credentialDomains: selected.manifest.hostManagedCredentialDomains,
                        platformSessionOverride: isolatedPlatformSession,
                        logHandler: logHandler,
                        // Validation may read its isolated candidate for plugin-side signing.
                        isolatesRenewalCredentials: false
                    )
                )
            } else {
                plugin = selected
            }
            if sensitivePluginCall {
                await plugin.runtime.beginSensitiveLoggingSuppression(
                    apiTokenSession: tokenEnabled,
                    loginDiagnosticSecrets: tokenEnabled && isolatedPlatformSession != nil && function == "validateCredential"
                        ? [payload["apiToken"] as? String, payload["clientSecret"] as? String].compactMap { $0 } : []
                )
            }
            do {
                if let tokenSnapshot {
                    try await apiTokenVault.register(plugin.runtime, pluginId: pluginId, generation: tokenSnapshot.generation)
                }
                try await plugin.load()
                try Task.checkCancellation()
                if requiresCacheRuntimeGate,
                   !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                    throw CancellationError()
                }
                let result = try await plugin.runtime.callPluginFunction(
                    name: function,
                    payload: payload,
                    checkSynchronousException: tokenEnabled || plugin.runtime.isolatesRenewalCredentials,
                    consoleContext: consoleInvocationContext
                )
                try Task.checkCancellation()
                if tokenEnabled, !JSONSerialization.isValidJSONObject(result) {
                    throw LiveParsePluginError.invalidReturnValue("API 插件返回了无效响应。")
                }
                if tokenEnabled, isolatedPlatformSession != nil {
                    await plugin.runtime.retireCredentialGeneration()
                }
                if let tokenSnapshot {
                    try await apiTokenVault.check(pluginId: pluginId, generation: tokenSnapshot.generation)
                }
                if requiresCacheRuntimeGate,
                   !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                    throw CancellationError()
                }
                if sensitivePluginCall && !tokenEnabled && !plugin.runtime.isolatesRenewalCredentials {
                    await plugin.runtime.endSensitiveLoggingSuppression()
                }

                let elapsed = CFAbsoluteTimeGetCurrent() - startTime
#if DEBUG
                if case .loginChallenge = sensitiveConsolePolicy {
                    Logger.debug(
                        """
                        [PluginLogin][FUNCTION]
                        pluginId=\(pluginId)
                        function=\(function)
                        request=\(Self.sensitiveRequestSummary(policy: sensitiveConsolePolicy, payload: payload))
                        response=\(Self.sensitiveResponseSummary(policy: sensitiveConsolePolicy, value: result))
                        duration=\(String(format: "%.3f", elapsed))s
                        """,
                        category: .plugin
                    )
                }
#endif
                if let consoleEntryId {
                    let responseStr: String?
                    if sensitivePluginCall {
                        responseStr = Self.sensitiveResponseSummary(
                            policy: sensitiveConsolePolicy,
                            value: result
                        )
                    } else if consoleEntryKind == .highFrequency,
                              consoleInvocationContext?.diagnosticSessionID != nil {
                        responseStr = Self.highFrequencyResponseSummary(
                            function: function,
                            value: result
                        )
                    } else if consoleInvocationContext?.diagnosticSessionID != nil,
                              let string = result as? String {
                        // A string result may itself be the wire HTML/JSON text.
                        // Keep it verbatim for diagnostics instead of wrapping it
                        // as an escaped JSON string.
                        responseStr = Self.redactedMediaTransformConsoleText(string)
                    } else {
                        let consoleResult = Self.redactedLoginTransactionConsoleValue(result)
                        let serialized = (try? String(
                            data: JSONSerialization.data(
                                withJSONObject: consoleResult,
                                options: [.fragmentsAllowed]
                            ),
                            encoding: .utf8
                        ))
                        responseStr = consoleInvocationContext?.diagnosticSessionID == nil
                            ? serialized.map { String($0.prefix(2_000)) }
                            : serialized
                    }
                    await console.updateStatus(
                        id: consoleEntryId,
                        status: .success,
                        duration: elapsed,
                        responseBody: responseStr
                    )
                }
                if requiresCacheRuntimeGate,
                   !isCurrentRuntime(selected.runtime, pluginId: pluginId) {
                    throw CancellationError()
                }
                return result
            } catch {
                if tokenEnabled, isolatedPlatformSession != nil {
                    await plugin.runtime.retireCredentialGeneration()
                }
                if sensitivePluginCall {
                    if error is CancellationError {
                        // A JavaScript Promise cannot be force-cancelled. Its
                        // late continuation could still print credential text,
                        // so leave the old runtime permanently muted and ensure
                        // future calls resolve a fresh runtime.
                        await plugin.runtime.abandonInFlightOperations()
                        evict(pluginId: pluginId, ifRuntime: plugin.runtime)
                    } else if !tokenEnabled && !plugin.runtime.isolatesRenewalCredentials {
                        await plugin.runtime.endSensitiveLoggingSuppression()
                    }
                }
                throw error
            }
        } catch {
            if requiresCacheRuntimeGate,
               !isCurrentRuntime(selectedPlugin.runtime, pluginId: pluginId) {
                throw CancellationError()
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
#if DEBUG
            if case .loginChallenge = sensitiveConsolePolicy {
                Logger.debug(
                    """
                    [PluginLogin][FUNCTION][FAILURE]
                    pluginId=\(pluginId)
                    function=\(function)
                    request=\(Self.sensitiveRequestSummary(policy: sensitiveConsolePolicy, payload: payload))
                    error=\(Self.sensitiveErrorSummary(policy: sensitiveConsolePolicy, error: error))
                    duration=\(String(format: "%.3f", elapsed))s
                    """,
                    category: .plugin
                )
            }
#endif
            if let consoleEntryId {
                let errorMessage = consoleEntryKind == .highFrequency
                        && consoleInvocationContext?.diagnosticSessionID != nil
                        && !sensitivePluginCall
                    ? "High-frequency plugin call failed [details omitted]"
                    : sensitivePluginCall
                        ? Self.sensitiveErrorSummary(
                            policy: sensitiveConsolePolicy,
                            error: error
                        )
                        : error.localizedDescription
                await console.updateStatus(
                    id: consoleEntryId,
                    status: .error,
                    duration: elapsed,
                    errorMessage: errorMessage
                )
            }
            if let tokenSnapshot, tokenSnapshot.record?.deviceCredential == nil, self === LiveParsePlugins.shared,
               case let LiveParsePluginError.standardized(value) = error, value.code == .authRequired {
                let reason = value.context["reason"] ?? ""
                if ["api_token_invalid", "api_token_expired", "api_token_revoked"].contains(reason) {
                    await PlatformAPITokenService.shared.recordUnavailable(
                        pluginId: pluginId, generation: tokenSnapshot.generation,
                        state: reason == "api_token_expired" ? "expired" : "invalid"
                    )
                }
            }
            throw tokenEnabled ? APITokenCallPolicy.safeError(error) : error
        }
    }

    private static func consoleEntryKind(function: String) -> PluginConsoleEntryKind {
        switch function {
        case "onDanmakuFrame", "onDanmakuTick":
            return .highFrequency
        default:
            return .invocation
        }
    }

    private func isCurrentRuntime(_ runtime: JSRuntime, pluginId: String) -> Bool {
        lock.withLock { loadedPlugins[pluginId]?.runtime === runtime }
    }

    static func highFrequencyRequestSummary(
        function: String,
        payload: [String: Any]
    ) -> String {
        var summary: [String: Any] = [
            "function": function,
            "hasConnectionId": nonemptyString(payload["connectionId"])
        ]
        switch function {
        case "onDanmakuFrame":
            summary["frameType"] = allowedString(
                payload["frameType"],
                values: ["text", "binary", "http_response"]
            ) ?? "unknown"
            if let text = payload["text"] as? String {
                summary["textByteCount"] = text.utf8.count
            }
            if let encoded = payload["bytesBase64"] as? String {
                summary["binaryByteCount"] = decodedBase64ByteCount(encoded)
            }
            addBoundedInteger(payload["statusCode"], key: "statusCode", to: &summary)
            if let headers = payload["responseHeaders"] as? [String: Any] {
                summary["responseHeaderCount"] = headers.count
            } else if let headers = payload["responseHeaders"] as? [String: String] {
                summary["responseHeaderCount"] = headers.count
            }
        case "onDanmakuTick":
            summary["reason"] = allowedString(
                payload["reason"],
                values: ["heartbeat", "polling"]
            ) ?? "unknown"
        default:
            break
        }
        return consoleJSONString(summary)
    }

    static func highFrequencyResponseSummary(function: String, value: Any) -> String {
        var summary: [String: Any] = ["function": function]
        guard let response = value as? [String: Any] else {
            summary["responseType"] = String(describing: type(of: value))
            return consoleJSONString(summary)
        }
        if let ok = response["ok"] as? Bool {
            summary["ok"] = ok
        }
        summary["messageCount"] = (response["messages"] as? [Any])?.count ?? 0
        summary["writeCount"] = (response["writes"] as? [Any])?.count ?? 0
        summary["hasTimer"] = response["timer"] != nil && !(response["timer"] is NSNull)
        summary["hasPoll"] = response["poll"] != nil && !(response["poll"] is NSNull)
        return consoleJSONString(summary)
    }

    private static func decodedBase64ByteCount(_ encoded: String) -> Int {
        let characterCount = encoded.utf8.reduce(into: 0) { count, byte in
            if byte != 0x0A, byte != 0x0D, byte != 0x20, byte != 0x09 {
                count += 1
            }
        }
        guard characterCount > 0 else { return 0 }
        let padding = encoded.reversed().prefix(2).prefix { $0 == "=" }.count
        return max(0, characterCount / 4 * 3 - padding)
    }

    static func sensitiveRequestSummary(
        policy: SensitivePluginConsolePolicy,
        payload: [String: Any]
    ) -> String {
        guard case .loginChallenge(let operation) = policy else {
            return "<sensitive request omitted>"
        }

        var summary: [String: Any] = ["privacy": "sensitive fields redacted"]
        switch operation {
        case .create:
            summary["transactionId"] = "<redacted>"
            summary["platform"] = allowedString(
                payload["platform"],
                values: ["ios", "macos", "tvos"]
            ) ?? "unknown"
            if let bootstrap = payload["bootstrap"] as? [String: Any] {
                var bootstrapSummary: [String: Any] = [
                    "state": allowedString(
                        bootstrap["state"],
                        values: ["ok", "timeout", "failed", "skipped"]
                    ) ?? "unknown"
                ]
                bootstrapSummary["cookieNameCount"] = min(
                    (bootstrap["cookieNames"] as? [Any])?.count ?? 0,
                    64
                )
                addBoundedInteger(bootstrap["navigations"], key: "navigations", to: &bootstrapSummary)
                addBoundedInteger(bootstrap["elapsedMs"], key: "elapsedMs", to: &bootstrapSummary)
                summary["bootstrap"] = bootstrapSummary
            }
        case .poll:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
        case .submitVerification:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
            summary["verificationId"] = "<redacted>"
            summary["code"] = "<redacted>"
        case .resendVerification:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
            summary["verificationId"] = "<redacted>"
        case .push:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
            summary["event"] = allowedString(
                payload["event"],
                values: ["message", "tick"]
            ) ?? "unknown"
            summary["hasFrame"] = payload["frame"] != nil
        case .cancel:
            summary["transactionId"] = "<redacted>"
            summary["challengeId"] = "<redacted>"
        }
        return consoleJSONString(summary)
    }

    static func sensitiveResponseSummary(
        policy: SensitivePluginConsolePolicy,
        value: Any
    ) -> String {
        guard case .loginChallenge(let operation) = policy,
              let response = value as? [String: Any] else {
            return "<sensitive response omitted>"
        }

        var summary: [String: Any] = ["privacy": "sensitive fields redacted"]
        switch operation {
        case .create:
            summary["kind"] = allowedString(response["kind"], values: ["qrcode"]) ?? "unknown"
            addBoundedInteger(response["pollIntervalMs"], key: "pollIntervalMs", to: &summary)
            summary["hasExpiration"] = numericValue(response["expiresAt"]) != nil
            summary["hasHint"] = nonemptyString(response["hint"])
            summary["challengeId"] = "<redacted>"
            summary["qrContent"] = "<redacted>"
            summary["hasQRImage"] = nonemptyString(response["qrImage"])
            summary["hasPush"] = response["push"] != nil
        case .poll:
            summary["state"] = allowedString(
                response["state"],
                values: ["waiting", "scanned", "verification_required", "confirmed", "expired", "failed"]
            ) ?? "unknown"
            addBoundedInteger(response["rawStatus"], key: "rawStatus", to: &summary)
            if let ready = response["credentialReady"] as? Bool {
                summary["credentialReady"] = ready
            }
            summary["hasMessage"] = nonemptyString(response["message"])
            if let verification = response["verification"] as? [String: Any] {
                summary["verification"] = verificationConsoleSummary(verification)
            }
        case .submitVerification:
            summary["state"] = allowedString(
                response["state"],
                values: ["accepted", "rejected"]
            ) ?? "unknown"
            summary["hasMessage"] = nonemptyString(response["message"])
            if let verification = response["verification"] as? [String: Any] {
                summary["verification"] = verificationConsoleSummary(verification)
            }
        case .resendVerification:
            summary["verification"] = verificationConsoleSummary(response)
        case .push:
            if let pollNow = response["pollNow"] as? Bool {
                summary["pollNow"] = pollNow
            }
            if let close = response["close"] as? Bool {
                summary["close"] = close
            }
            summary["sendFrameCount"] = (response["send"] as? [Any])?.count ?? 0
        case .cancel:
            if let ok = response["ok"] as? Bool {
                summary["ok"] = ok
            }
        }
        return consoleJSONString(summary)
    }

    static func sensitiveErrorSummary(
        policy: SensitivePluginConsolePolicy,
        error: Error
    ) -> String {
        guard case .loginChallenge = policy else {
            return "Sensitive plugin call failed"
        }
        if case .standardized(let standard)? = error as? LiveParsePluginError {
            return "Login challenge failed [\(standard.code.rawValue)]"
        }
        if error is CancellationError {
            return "Login challenge cancelled"
        }
        return "Login challenge failed [details omitted]"
    }

    private static func verificationConsoleSummary(_ value: [String: Any]) -> [String: Any] {
        var summary: [String: Any] = [
            "kind": allowedString(value["kind"], values: ["sms_code"]) ?? "unknown",
            "verificationId": "<redacted>",
            "hasPrompt": nonemptyString(value["prompt"]),
            "hasDestination": nonemptyString(value["maskedDestination"])
        ]
        addBoundedInteger(value["codeLength"], key: "codeLength", to: &summary)
        addBoundedInteger(value["resendAfterMs"], key: "resendAfterMs", to: &summary)
        if let canResend = value["canResend"] as? Bool {
            summary["canResend"] = canResend
        }
        return summary
    }

    private static func allowedString(_ value: Any?, values: Set<String>) -> String? {
        guard let value = value as? String else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return values.contains(normalized) ? normalized : nil
    }

    private static func nonemptyString(_ value: Any?) -> Bool {
        guard let value = value as? String else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func numericValue(_ value: Any?) -> Int? {
        guard !(value is Bool), let number = value as? NSNumber else { return nil }
        let candidate = number.int64Value
        guard candidate >= -1_000_000_000_000, candidate <= 1_000_000_000_000 else { return nil }
        return Int(candidate)
    }

    private static func addBoundedInteger(
        _ value: Any?,
        key: String,
        to summary: inout [String: Any]
    ) {
        if let value = numericValue(value) {
            summary[key] = value
        }
    }

    private static func consoleJSONString(_ value: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "<safe summary unavailable>"
        }
        return string
    }

    static func containsLoginTransactionIdentifier(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            for (key, nested) in dictionary {
                if key.lowercased() == "transactionid" { return true }
                if containsLoginTransactionIdentifier(nested) { return true }
            }
        } else if let array = value as? [Any] {
            return array.contains(where: containsLoginTransactionIdentifier)
        }
        return false
    }

    static func containsSensitiveConsoleValue(_ value: Any, key: String? = nil) -> Bool {
        if let key, isSensitiveConsoleKey(key) { return true }
        if let dictionary = value as? [String: Any] {
            return dictionary.contains { item in
                containsSensitiveConsoleValue(item.value, key: item.key)
            }
        }
        if let array = value as? [Any] {
            return array.contains { containsSensitiveConsoleValue($0) }
        }
        return false
    }

    private static func isSensitivePluginFunction(_ function: String) -> Bool {
        switch function.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "setcredential", "clearcredential", "validatecredential", "getcredentialstatus", "refreshcredential",
             "startdevicelogin", "polldevicelogin", "canceldevicelogin", "refreshdevicecredential", "resetdeviceauth",
             // Playback retrieval can obtain keys before the host decodes the
             // response. Suppress plugin/HTTP logs for the entire invocation.
             "getplayback", "getplayargs", "refreshplayback":
            return true
        default:
            return false
        }
    }

    static func redactedLoginTransactionConsoleValue(_ value: Any, key: String? = nil) -> Any {
        if let key {
            let lowered = key.lowercased()
            if lowered == "mediatransform" || isSensitiveConsoleKey(lowered) {
                return "<redacted>"
            }
            if lowered == "url", let string = value as? String {
                guard var components = URLComponents(string: string) else { return "<redacted>" }
                components.query = nil
                components.fragment = nil
                return components.string ?? "<redacted>"
            }
        }

        if let dictionary = value as? [String: Any] {
            return dictionary.reduce(into: [String: Any]()) { result, item in
                result[item.key] = redactedLoginTransactionConsoleValue(item.value, key: item.key)
            }
        }
        if let array = value as? [Any] {
            return array.map { redactedLoginTransactionConsoleValue($0) }
        }
        if let text = value as? String {
            return redactedMediaTransformConsoleText(text)
        }
        return value
    }

    /// Diagnostic string results may themselves contain the playback wire JSON.
    static func redactedMediaTransformConsoleText(_ text: String) -> String {
        guard text.range(of: "mediaTransform", options: .caseInsensitive) != nil else { return text }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] || object is [Any],
              let redacted = try? JSONSerialization.data(
                withJSONObject: redactedLoginTransactionConsoleValue(object),
                options: [.fragmentsAllowed]
              ), let output = String(data: redacted, encoding: .utf8) else {
            return "<redacted media transform payload>"
        }
        return output
    }

    private static func isSensitiveConsoleKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        let redactedKeys: Set<String> = [
            "transactionid", "challengeid", "qrcontent", "qrimage", "credential", "cookie", "set-cookie",
            "loginid", "usercode", "verificationuri", "device_code", "devicecode",
            "setcookies", "authorization", "location", "headers", "requestheaders",
            "responseheaders", "body", "bodytext", "bodybase64", "requestbody", "responsebody",
            "decryption", "decryption_key", "audiourl", "audioheaders"
        ]
        return redactedKeys.contains(lowered)
            || lowered.contains("token")
            || lowered.contains("cookie")
    }

    public func callDecodable<T: Decodable>(
        pluginId: String,
        function: String,
        payload: [String: Any] = [:],
        sensitive: Bool = false,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        do {
            let value = try await call(
                pluginId: pluginId,
                function: function,
                payload: payload,
                sensitive: sensitive
            )
            // The runtime maps null/undefined to NSNull. Allow it through JSON
            // serialization so JSONDecoder can report a typed decoding error
            // instead of Foundation raising an uncaught Objective-C exception.
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return try decoder.decode(T.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiveParsePluginError {
            throw error
        } catch let error as VodCatalogError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidReturnValue(
                "Decoding \(String(describing: T.self)) failed in \(pluginId).\(function): \(error.localizedDescription)"
            )
        }
    }

    /// Validate an uncommitted credential in a short-lived runtime. Host
    /// Native `platform_cookie` and `cookieInject` requests in that runtime use
    /// the candidate; JavaScript cannot read it, and cached business runtimes
    /// continue to use only the canonical committed vault entry.
    func callDecodableUsingIsolatedCredential<T: Decodable>(
        pluginId: String,
        function: String,
        payload: [String: Any],
        cookie: String,
        uid: String?,
        runtimeLease: LiveParsePluginRuntimeLease? = nil,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        let isolatedSession = LiveParsePlatformSession(
            cookie: cookie.trimmingCharacters(in: .whitespacesAndNewlines),
            uid: uid?.trimmingCharacters(in: .whitespacesAndNewlines),
            updatedAt: .now
        )
        do {
            let value = try await performCall(
                pluginId: pluginId,
                function: function,
                payload: payload,
                sensitive: true,
                sensitiveConsolePolicy: .omitted,
                hostManagesCredentialVault: true,
                isolatedPlatformSession: isolatedSession,
                runtimeLease: runtimeLease
            )
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return try decoder.decode(T.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiveParsePluginError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidReturnValue(
                "Decoding \(String(describing: T.self)) failed in \(pluginId).\(function): \(error.localizedDescription)"
            )
        }
    }

    func callDecodable<T: Decodable>(
        using runtimeLease: LiveParsePluginRuntimeLease,
        function: String,
        payload: [String: Any],
        sensitive: Bool,
        sensitiveConsolePolicy: SensitivePluginConsolePolicy = .omitted,
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        do {
            let value = try await performCall(
                pluginId: runtimeLease.pluginId,
                function: function,
                payload: payload,
                sensitive: sensitive,
                sensitiveConsolePolicy: sensitiveConsolePolicy,
                // Challenge function names are manifest-controlled. They must
                // never trigger the manager's reserved credential mutators.
                hostManagesCredentialVault: true,
                isolatedPlatformSession: nil,
                runtimeLease: runtimeLease
            )
            let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
            return try decoder.decode(T.self, from: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LiveParsePluginError {
            throw error
        } catch {
            throw LiveParsePluginError.invalidReturnValue(
                "Decoding \(String(describing: T.self)) failed in \(runtimeLease.pluginId).\(function): \(error.localizedDescription)"
            )
        }
    }

    /// A device attempt owns one isolated runtime from start through candidate
    /// validation. It cannot change the committed account's browsing caches.
    func deviceLoginRuntimeLease(pluginId: String) throws -> LiveParsePluginRuntimeLease {
        let selected = try resolve(pluginId: pluginId)
        let isolated = LiveParseLoadedPlugin(manifest: selected.manifest, rootDirectory: selected.rootDirectory,
            location: selected.location, runtime: JSRuntime(pluginId: pluginId, session: session,
                nativeStream: selected.manifest.nativeStream, loginTransactionStore: .shared,
                credentialDomains: selected.manifest.hostManagedCredentialDomains,
                platformSessionOverride: .init(cookie: "", uid: nil, updatedAt: .now), logHandler: logHandler))
        return LiveParsePluginRuntimeLease(
            pluginId: pluginId,
            version: selected.manifest.version,
            credentialDomains: selected.manifest.hostManagedCredentialDomains,
            credentialKinds: Set(selected.manifest.auth?.credentialKinds ?? []),
            plugin: isolated,
            versionLeaseToken: LiveParsePluginVersionLeaseToken(
                pluginId: pluginId,
                version: selected.manifest.version
            ),
            runtimeLeaseToken: LiveParsePluginRuntimeLeaseToken(runtime: isolated.runtime)
        )
    }

    /// This internal path deliberately bypasses Cookie mutator interception and
    /// committed-payload injection. All output, including successful responses,
    /// remains suppressed for the entire lifetime of the runtime.
    func callDeviceAuth<T: Decodable & Sendable>(using lease: LiveParsePluginRuntimeLease, function: String, payload: [String: Any]) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: payload)
        do {
            return try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    await lease.plugin.runtime.beginSensitiveLoggingSuppression(apiTokenSession: true, deviceAuthSession: true)
                    try await lease.plugin.load()
                    let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                    let result = try await lease.plugin.runtime.callPluginFunction(name: function, payload: input, checkSynchronousException: true)
                    guard JSONSerialization.isValidJSONObject(result) else { throw APITokenError.invalid }
                    return try JSONSerialization.data(withJSONObject: result)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(30))
                    throw LiveParsePluginError.standardized(.init(code: .timeout, message: "授权请求超时。"))
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw APITokenError.invalid }
                return try JSONDecoder().decode(T.self, from: result)
            }
        } catch { throw APITokenCallPolicy.safeError(error) }
    }

    func finishDeviceAuth(_ lease: LiveParsePluginRuntimeLease, loginId: String) async {
        struct Receipt: Decodable, Sendable {}
        let _: Receipt? = try? await callDeviceAuth(using: lease, function: "cancelDeviceLogin", payload: ["loginId": loginId])
        await lease.plugin.runtime.retireCredentialGeneration(resetDeviceAuth: true)
    }

    func registerDeviceRuntime(_ lease: LiveParsePluginRuntimeLease, generation: UUID) async throws {
        try await apiTokenVault.register(lease.plugin.runtime, pluginId: lease.pluginId, generation: generation)
    }

    private func extractCredentialCookie(from payload: [String: Any]) -> (String, String?) {
        // 支持 payload = { credential: { cookie, uid } } 或扁平 { cookie, uid }
        if let credential = payload["credential"] as? [String: Any] {
            let cookie = (credential["cookie"] as? String)
                ?? (credential["Cookie"] as? String)
                ?? ""
            let uid = credential["uid"] as? String
            return (cookie, uid)
        }
        if let cookie = payload["cookie"] as? String {
            return (cookie, payload["uid"] as? String)
        }
        return ("", nil)
    }
}

private extension LiveParsePluginManager {
    struct Candidate {
        let manifest: LiveParsePluginManifest
        let manifestURL: URL
        let rootDirectory: URL
        let location: LiveParseLoadedPlugin.Location
    }

    func selectBestCandidate(pluginId: String, pinnedVersion: String?, lastGood: String?) throws -> Candidate {
        let sandboxCandidates = try discoverSandboxCandidates(pluginId: pluginId)
        let builtInCandidates = try discoverBuiltInCandidates(pluginId: pluginId)
        let allCandidates = sandboxCandidates + builtInCandidates

        func preferredCandidate(in candidates: [Candidate]) -> Candidate? {
            candidates.max { lhs, rhs in
                let versionCompare = semverCompare(lhs.manifest.version, rhs.manifest.version)
                if versionCompare != 0 {
                    return versionCompare < 0
                }
                if lhs.location != rhs.location {
                    return lhs.location == .builtIn && rhs.location == .sandbox
                }
                return lhs.rootDirectory.path < rhs.rootDirectory.path
            }
        }

        if let pinnedVersion {
            if let hit = preferredCandidate(in: allCandidates.filter({ $0.manifest.version == pinnedVersion })) {
                return hit
            }
            throw LiveParsePluginError.pluginNotFound("\(pluginId)@\(pinnedVersion)")
        }

        guard let best = preferredCandidate(in: allCandidates) else {
            throw LiveParsePluginError.pluginNotFound(pluginId)
        }

        if let lastGood,
           semverCompare(lastGood, best.manifest.version) >= 0,
           let hit = preferredCandidate(in: allCandidates.filter({ $0.manifest.version == lastGood })) {
            return hit
        }

        return best
    }

    func discoverSandboxCandidates(pluginId: String) throws -> [Candidate] {
        let versionDirs = storage.listInstalledVersions(pluginId: pluginId)
        return try versionDirs.compactMap { dir in
            let manifestURL = dir.appendingPathComponent("manifest.json", isDirectory: false)
            guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
            let manifest = try LiveParsePluginManifest.load(from: manifestURL)
            guard manifest.pluginId == pluginId else { return nil }
            return Candidate(manifest: manifest, manifestURL: manifestURL, rootDirectory: dir, location: .sandbox)
        }
    }

    func discoverBuiltInCandidates(pluginId: String) throws -> [Candidate] {
        guard let resourceURL = bundle.resourceURL else {
            return []
        }

        // 兼容两种内置资源布局：
        // 1) 目录结构：Plugins/<pluginId>/manifest.json (理想情况)
        // 2) 资源被“扁平化”拷贝到 bundle 根目录：lp_plugin_<id>_<ver>_manifest.json（当前 SwiftPM 构建常见）

        let pluginsRoot = resourceURL.appendingPathComponent("Plugins", isDirectory: true)
        if FileManager.default.fileExists(atPath: pluginsRoot.path) {
            return try discoverBuiltInCandidatesFolderMode(pluginId: pluginId, pluginsRoot: pluginsRoot)
        }
        return try discoverBuiltInCandidatesFlatMode(pluginId: pluginId, resourceURL: resourceURL)
    }

    func discoverBuiltInCandidatesFolderMode(pluginId: String, pluginsRoot: URL) throws -> [Candidate] {
        guard let enumerator = FileManager.default.enumerator(
            at: pluginsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [Candidate] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent == "manifest.json" else { continue }
            let manifest = try LiveParsePluginManifest.load(from: url)
            guard manifest.pluginId == pluginId else { continue }
            results.append(Candidate(manifest: manifest, manifestURL: url, rootDirectory: url.deletingLastPathComponent(), location: .builtIn))
        }
        return results
    }

    func discoverBuiltInCandidatesFlatMode(pluginId: String, resourceURL: URL) throws -> [Candidate] {
        guard let enumerator = FileManager.default.enumerator(
            at: resourceURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [Candidate] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard name.hasPrefix("lp_plugin_") && name.hasSuffix("_manifest.json") else { continue }
            let manifest = try LiveParsePluginManifest.load(from: url)
            guard manifest.pluginId == pluginId else { continue }
            results.append(Candidate(manifest: manifest, manifestURL: url, rootDirectory: url.deletingLastPathComponent(), location: .builtIn))
        }
        return results
    }

    func semverCompare(_ lhs: String, _ rhs: String) -> Int {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        }
        let a = parts(lhs)
        let b = parts(rhs)
        for i in 0..<3 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
        }
        return 0
    }
}
