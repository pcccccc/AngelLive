import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Plugin version pinning and rollback", .serialized)
@MainActor
struct PluginVersionControlTests {

    @Test("Pruning retains immediate previous version after upgrade so rollback stays available")
    func pruneRetainsPreviousVersionForRollback() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        for version in ["1.0.0", "2.0.0"] {
            try createPluginDirectory(storage: storage, pluginId: "fixture.plugin", version: version)
        }
        try storage.setLastGoodVersion(pluginId: "fixture.plugin", version: "2.0.0")

        let pruned = CacheMaintenanceService.prunePluginOldVersions(pluginId: "fixture.plugin", storage: storage)
        #expect(pruned.isEmpty)
        #expect(Set(storage.listInstalledVersions(pluginId: "fixture.plugin").map(\.lastPathComponent)) == ["1.0.0", "2.0.0"])

        // When a third version arrives, only the oldest beyond latest+previous is pruned.
        try createPluginDirectory(storage: storage, pluginId: "fixture.plugin", version: "3.0.0")
        try storage.setLastGoodVersion(pluginId: "fixture.plugin", version: "3.0.0")
        let prunedThree = CacheMaintenanceService.prunePluginOldVersions(pluginId: "fixture.plugin", storage: storage)
        #expect(prunedThree == ["1.0.0"])
        #expect(Set(storage.listInstalledVersions(pluginId: "fixture.plugin").map(\.lastPathComponent)) == ["2.0.0", "3.0.0"])
    }

    @Test("Pin, rollback, and unpin update activeVersion, rollbackCandidateVersion, and state cleanly")
    func pinRollbackAndUnpinFlow() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "PluginVersionControlTests.flow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let storage = try LiveParsePluginStorage(baseDirectory: root)
        try createPluginDirectory(storage: storage, pluginId: "fixture.plugin", version: "1.0.0")
        try createPluginDirectory(storage: storage, pluginId: "fixture.plugin", version: "2.0.0")
        try storage.setLastGoodVersion(pluginId: "fixture.plugin", version: "2.0.0")

        let runtime = LiveParsePluginManager(storage: storage)
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)

        let initial = manager.versionManagementInfo(for: "fixture.plugin")
        #expect(initial.activeVersion == "2.0.0")
        #expect(initial.pinnedVersion == nil)
        #expect(initial.cachedVersions == ["2.0.0", "1.0.0"])
        #expect(initial.rollbackCandidateVersion == "1.0.0")
        #expect(initial.canPinActiveVersion)

        // Pin current version 2.0.0.
        try manager.pinPlugin(pluginId: "fixture.plugin", version: "2.0.0")
        #expect(manager.isPinned(for: "fixture.plugin"))
        #expect(manager.pinnedVersion(for: "fixture.plugin") == "2.0.0")
        #expect(manager.activeVersion(for: "fixture.plugin") == "2.0.0")

        // Rollback to 1.0.0 (pins 1.0.0 so runtime selects 1.0.0).
        let rolledBack = try manager.rollbackPlugin(pluginId: "fixture.plugin")
        #expect(rolledBack == "1.0.0")
        let afterRollback = manager.versionManagementInfo(for: "fixture.plugin")
        #expect(afterRollback.activeVersion == "1.0.0")
        #expect(afterRollback.pinnedVersion == "1.0.0")
        #expect(afterRollback.rollbackCandidateVersion == "2.0.0")
        #expect(try runtime.resolveManifest(pluginId: "fixture.plugin").manifest.version == "1.0.0")

        // Unpin restores latest version 2.0.0.
        try manager.unpinPlugin(pluginId: "fixture.plugin")
        #expect(!manager.isPinned(for: "fixture.plugin"))
        #expect(manager.activeVersion(for: "fixture.plugin") == "2.0.0")
        #expect(try runtime.resolveManifest(pluginId: "fixture.plugin").manifest.version == "2.0.0")

        // Pinning a non-cached version throws.
        #expect(throws: PluginVersionControlError.versionNotCached("9.9.9")) {
            try manager.pinPlugin(pluginId: "fixture.plugin", version: "9.9.9")
        }
    }

    @Test("Pinned plugins are skipped by hasUpdate, silent updates, single update, and updateAllPlugins")
    func pinnedPluginBlocksAllUpdatePaths() async throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "PluginVersionControlTests.updates.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let storage = try LiveParsePluginStorage(baseDirectory: root)
        try createPluginDirectory(storage: storage, pluginId: "fixture.plugin", version: "1.0.0")
        let sourceURL = "https://source-a.example.invalid/plugins.json"
        try storage.setLastGoodVersion(pluginId: "fixture.plugin", version: "1.0.0", sourceURL: sourceURL)

        let runtime = LiveParsePluginManager(storage: storage)
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)
        manager.addSource(sourceURL)
        let remoteItem = LiveParseRemotePluginItem(
            pluginId: "fixture.plugin",
            version: "2.0.0",
            zipURL: "https://source-a.example.invalid/fixture-2.0.0.zip",
            sha256: String(repeating: "a", count: 64)
        )
        manager.sourceHealth[sourceURL] = .healthy(pluginCount: 1)
        manager.sourcePluginIds[sourceURL] = ["fixture.plugin"]
        manager.sourceRemotePlugins[sourceURL] = [
            RemotePluginDisplayItem(item: remoteItem, sourceURL: sourceURL, archive: .init())
        ]
        manager.displayedSources = [sourceURL]
        manager.publishCatalogs()

        // Before pinning: update is advertised and eligible.
        #expect(manager.hasUpdate(for: "fixture.plugin"))
        #expect(manager.canAttemptSilentUpdate(for: "fixture.plugin"))

        // After pinning: update is suppressed, silent/single/batch updates all skip it,
        // and versionManagementInfo still surfaces availableRemoteUpdateWhilePinned for UI notice.
        try manager.pinPlugin(pluginId: "fixture.plugin", version: "1.0.0")
        #expect(!manager.hasUpdate(for: "fixture.plugin"))
        #expect(!manager.canAttemptSilentUpdate(for: "fixture.plugin"))
        #expect(await !manager.updatePlugin(pluginId: "fixture.plugin", allowInteractiveConsent: true))
        #expect(await manager.updateAllPlugins(pluginIds: ["fixture.plugin"], allowInteractiveConsent: true) == 0)
        #expect(await manager.updateAllPlugins(pluginIds: ["fixture.plugin"], allowInteractiveConsent: false) == 0)

        let info = manager.versionManagementInfo(for: "fixture.plugin")
        #expect(info.isPinned)
        #expect(info.availableRemoteUpdateWhilePinned == "2.0.0")

        // Unpinning makes the update available again.
        try manager.unpinPlugin(pluginId: "fixture.plugin")
        #expect(manager.hasUpdate(for: "fixture.plugin"))
        #expect(manager.versionManagementInfo(for: "fixture.plugin").availableRemoteUpdateWhilePinned == nil)
    }

    private func createPluginDirectory(storage: LiveParsePluginStorage, pluginId: String, version: String) throws {
        let dir = try storage.validatedPluginVersionDirectory(pluginId: pluginId, version: version)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = LiveParsePluginManifest(
            pluginId: pluginId,
            version: version,
            apiVersion: 1,
            displayName: "Fixture Plugin",
            liveTypes: ["fixture-source"],
            entry: "plugin.js"
        )
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
        try Data("globalThis.getCategories = () => [];".utf8).write(to: dir.appendingPathComponent("plugin.js"), options: .atomic)
        LiveParsePluginStorage.bumpMutationRevision()
    }
}
