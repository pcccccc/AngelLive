import Foundation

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

    let logHandler: LogHandler?
    private let lock = NSLock()
    private var loadedPlugins: [String: LiveParseLoadedPlugin] = [:]
    // Metadata shares the runtime selection lock and contains no JS objects.
    private var resolvedManifests: [String: (stateRevision: UInt, storageRevision: UInt64, value: LiveParseResolvedManifest)] = [:]
    private var state: LiveParsePluginState
    private var stateRevision: UInt = 0

    var currentStateRevision: UInt { lock.withLock { stateRevision } }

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
        while true {
            let revision = currentStateRevision
            let storageRevision = LiveParsePluginStorage.currentMutationRevision
            let snapshot = storage.loadState()
            // Never publish a read that raced another reload, pin, or storage write.
            let retired = lock.withLock { () -> [LiveParseLoadedPlugin]? in
                guard revision == stateRevision,
                      storageRevision == LiveParsePluginStorage.currentMutationRevision else { return nil }
                state = snapshot
                stateRevision &+= 1
                let retired = Array(loadedPlugins.values)
                loadedPlugins.removeAll()
                resolvedManifests.removeAll()
                LiveParsePluginStorage.bumpMutationRevision()
                return retired
            }
            guard let retired else { continue }
            retired.forEach { $0.runtime.invalidateOwnedResources() }
            return
        }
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
    func evict(pluginId: String, ifRuntime runtime: JSRuntime) {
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

    func isCurrentRuntime(_ runtime: JSRuntime, pluginId: String) -> Bool {
        lock.withLock { loadedPlugins[pluginId]?.runtime === runtime }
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
        try BuiltInPluginIndex.entries(in: bundle).compactMap { entry in
            let manifest = try entry.manifest.get()
            guard manifest.pluginId == pluginId else { return nil }
            return Candidate(manifest: manifest, manifestURL: entry.url,
                             rootDirectory: entry.url.deletingLastPathComponent(), location: .builtIn)
        }
    }

    func semverCompare(_ lhs: String, _ rhs: String) -> Int {
        AngelLiveCore.semverCompare(lhs, rhs)
    }
}
