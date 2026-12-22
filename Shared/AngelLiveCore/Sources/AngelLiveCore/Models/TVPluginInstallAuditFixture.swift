#if DEBUG && os(tvOS)
import Foundation

/// One presentation owns one disposable catalog, including its downloads and installed versions.
@MainActor
public final class TVPluginInstallAuditFixture {
    public let manager: PluginSourceManager
    public let availability: PluginAvailabilityService
    private let runtime: LiveParsePluginManager
    private let root: URL
    private let suite: String

    private init() throws {
        let suite = "dev.angellive.tv-plugin-audit.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileWriteUnknown) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("installed"))
        let runtime = LiveParsePlugins.makeFixtureManager(storage: storage)
        self.root = root
        self.suite = suite
        self.runtime = runtime
        manager = PluginSourceManager(pluginManager: runtime, defaults: defaults,
                                      syncSourceChanges: false, hasInstalledPlugins: { true })
        availability = PluginAvailabilityService(
            initialInstalledPluginIds: ["fixture.alpha", "fixture.beta"], pluginManager: { runtime }
        )
    }

    public static func prepare() async throws -> TVPluginInstallAuditFixture {
        let fixture = try TVPluginInstallAuditFixture()
        let source = fixture.root.appendingPathComponent("index.json")
        let items = try await writeCatalog(to: source, runtime: fixture.runtime,
                                           installed: fixture.availability.installedPluginIds)
        try Task.checkCancellation()
        let manager = fixture.manager
        manager.addSource(source.absoluteString)
        guard manager.sourceURLs == [source.absoluteString] else { throw CocoaError(.fileReadCorruptFile) }
        await manager.fetchAllSourceIndexes()
        try Task.checkCancellation()
        // A partial catalog could send managementDisplayName to the host's shared platform registry.
        guard manager.remotePlugins.map(\.item) == items,
              items.allSatisfy({ manager.latestDisplayItem(for: $0.pluginId)?.item == $0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return fixture
    }

    @concurrent
    nonisolated private static func writeCatalog(
        to source: URL, runtime: LiveParsePluginManager, installed: [String]
    ) async throws -> [LiveParseRemotePluginItem] {
        try runtime.storage.ensureDirectories()
        let updater = LiveParsePluginUpdater(storage: runtime.storage, session: runtime.session)
        let script = Data("var LiveParsePlugin = { apiVersion: 1 };".utf8)
        let items = try ["alpha", "beta", "gamma", "delta", "epsilon", "zeta"].map { name in
            try Task.checkCancellation()
            let id = "fixture.\(name)"
            let manifest = LiveParsePluginManifest(
                pluginId: id, version: "1.0.0", apiVersion: 1, displayName: name.capitalized,
                liveTypes: [id], entry: "plugin.js", auth: name == "delta" ? ManifestAuth(required: true) : nil
            )
            let archive = try PlatformAppearanceThemeArchive.tvAuditZIP(manifest: manifest, script: script)
            let url = source.deletingLastPathComponent().appendingPathComponent("\(id).zip")
            try archive.write(to: url, options: .atomic)
            if installed.contains(id) {
                _ = try LiveParsePluginInstaller.install(zipData: archive, storage: runtime.storage)
            }
            return LiveParseRemotePluginItem(
                pluginId: id, version: manifest.version, platformName: manifest.displayName,
                zipURL: url.absoluteString, sha256: updater.sha256Hex(archive), auth: manifest.auth
            )
        }
        let index = LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: items)
        try JSONEncoder().encode(index).write(to: source, options: .atomic)
        return items
    }

    // Keep the files alive until the last cancelled install has finished unwinding.
    deinit {
        runtime.session.invalidateAndCancel()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        do { try FileManager.default.removeItem(at: root) }
        catch CocoaError.fileNoSuchFile {}
        catch { Logger.warning("无法清理插件审查临时目录", category: .plugin) }
    }
}
#endif
