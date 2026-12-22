#if os(macOS)
import Foundation
import os
import Testing
@testable import AngelLiveCore

extension PluginUpdateSecurityTests {
    @MainActor
    final class SecurityConsent: PluginInstallConsentRequesting {
        var allow = false
        private(set) var count = 0
        func requestConsent(reason: PluginInstallConsentReason) async -> Bool {
            count += 1
            return allow
        }
    }

    @MainActor
    struct SecurityCatalog {
        let root = temporaryDirectoryURL()
        let suite = UUID().uuidString
        let defaults: UserDefaults
        let storage: LiveParsePluginStorage
        let runtime: LiveParsePluginManager
        let updater: LiveParsePluginUpdater
        let manager: PluginSourceManager
        let source: URL
        let otherSource: URL

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            source = root.appendingPathComponent("source-a.json")
            otherSource = root.appendingPathComponent("source-b.json")
            defaults = try #require(UserDefaults(suiteName: suite))
            defaults.set([source.absoluteString, otherSource.absoluteString], forKey: "AngelLive.PluginSource.URLs")
            storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("installed"))
            let session = URLSession(configuration: .ephemeral)
            runtime = LiveParsePluginManager(storage: storage, session: session)
            updater = LiveParsePluginUpdater(storage: storage, session: session)
            manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)
            try publish([], at: source)
            try publish([], at: otherSource)
        }

        func archive(id: String = "fixture.plugin", version: String, domains: [String] = [], indexed: Bool = false,
                     auth: ManifestAuth? = nil, script: String = "var LiveParsePlugin = { apiVersion: 1 };") async throws -> LiveParseRemotePluginItem {
            let directory = root.appendingPathComponent(UUID().uuidString)
            let flow = domains.first.map { ManifestLoginFlow(loginURL: "https://\($0)", cookieDomains: domains, authSignalCookies: []) }
            let manifest = LiveParsePluginManifest(pluginId: id, version: version, apiVersion: 1, liveTypes: ["fixture"], entry: "plugin.js", auth: auth, loginFlow: flow)
            let zipURL = root.appendingPathComponent("\(UUID().uuidString).zip")
            let status = try await PluginArchiveFixture.write(manifest, script: script, in: directory, to: zipURL)
            try #require(status == 0)
            return LiveParseRemotePluginItem(pluginId: id, version: version, zipURL: zipURL.absoluteString,
                                             sha256: updater.sha256Hex(try Data(contentsOf: zipURL)), requiresLogin: indexed)
        }

        func installInitial() async throws {
            let item = try await archive(version: "1.0.0")
            _ = try await updater.installAndActivate(item: item, manager: runtime, sourceURL: source.absoluteString)
        }

        func publish(_ items: [LiveParseRemotePluginItem], at url: URL) throws {
            try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: items)).write(to: url, options: .atomic)
        }

        func snapshot(version: String = "1.0.0") throws -> [Data] {
            let directory = try storage.validatedPluginVersionDirectory(pluginId: "fixture.plugin", version: version)
            return try [Data(contentsOf: directory.appendingPathComponent("manifest.json")), Data(contentsOf: directory.appendingPathComponent("plugin.js")), Data(contentsOf: storage.stateFileURL)]
        }

        func cleanUp() {
            runtime.session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }
}
#endif
