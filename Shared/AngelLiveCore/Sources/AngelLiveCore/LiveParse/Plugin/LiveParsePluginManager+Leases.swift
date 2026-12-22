import Foundation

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
    let plugin: LiveParseLoadedPlugin
    fileprivate let versionLeaseToken: LiveParsePluginVersionLeaseToken
    fileprivate let runtimeLeaseToken: LiveParsePluginRuntimeLeaseToken
}

public struct LiveParseResolvedManifest: Sendable {
    public let manifest: LiveParsePluginManifest
    public let rootDirectory: URL
    public let location: LiveParseLoadedPlugin.Location
    public let manifestURL: URL?

    init(_ plugin: LiveParseLoadedPlugin) {
        manifest = plugin.manifest
        rootDirectory = plugin.rootDirectory
        location = plugin.location
        manifestURL = plugin.manifestURL
    }

    init(manifest: LiveParsePluginManifest, rootDirectory: URL, location: LiveParseLoadedPlugin.Location, manifestURL: URL?) {
        self.manifest = manifest
        self.rootDirectory = rootDirectory
        self.location = location
        self.manifestURL = manifestURL
    }
}

extension LiveParsePluginManager {
    @concurrent
    func makeRuntimeLease(
        pluginId: String, loginTransactionStore: LoginTransactionStore = .shared
    ) async throws -> LiveParsePluginRuntimeLease {
        try Task.checkCancellation()
        return try runtimeLease(pluginId: pluginId, loginTransactionStore: loginTransactionStore)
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
            let result = try await AsyncDeadline.run(
                timeout: .seconds(30),
                timeoutError: LiveParsePluginError.standardized(.init(code: .timeout, message: "授权请求超时。"))
            ) {
                await lease.plugin.runtime.beginSensitiveLoggingSuppression(apiTokenSession: true, deviceAuthSession: true)
                try await lease.plugin.load()
                let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                let result = try await lease.plugin.runtime.callPluginFunction(name: function, payload: input, checkSynchronousException: true)
                guard JSONSerialization.isValidJSONObject(result) else { throw APITokenError.invalid }
                return try JSONSerialization.data(withJSONObject: result)
            }
            return try JSONDecoder().decode(T.self, from: result)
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
}
