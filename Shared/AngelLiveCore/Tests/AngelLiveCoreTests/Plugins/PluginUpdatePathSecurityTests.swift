import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Plugin update path and session security")
struct PluginUpdatePathSecurityTests {
    @Test("Invalid path components are rejected at every input boundary", arguments: ["", ".", "..", "../", " ", " a", "a ", "a/b", "a\\b", "a\n", "a\u{0000}", "a\u{0001}b"])
    func invalidComponents(_ value: String) throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("store"))
        let sibling = root.appendingPathComponent("sibling")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let marker = sibling.appendingPathComponent("marker")
        try Data("keep".utf8).write(to: marker)

        for isID in [true, false] {
            let id = isID ? value : "fixture.plugin"
            let version = isID ? "1.0.0" : value
            let manifest = LiveParsePluginManifest(pluginId: id, version: version, apiVersion: 1, liveTypes: ["fixture"], entry: "plugin.js")
            let item = LiveParseRemotePluginItem(pluginId: id, version: version, zipURL: "https://source-a.example.invalid/a.zip", sha256: "0")
            let index = LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: [item])
            expectInvalidManifest { _ = try JSONDecoder().decode(LiveParsePluginManifest.self, from: JSONEncoder().encode(manifest)) }
            expectInvalidManifest { _ = try JSONDecoder().decode(LiveParseRemotePluginIndex.self, from: JSONEncoder().encode(index)) }
            expectInvalidManifest { _ = try storage.validatedPluginVersionDirectory(pluginId: id, version: version) }
        }
        expectInvalidManifest { _ = try storage.validatedPluginDirectory(pluginId: value) }
        #expect(storage.listInstalledVersions(pluginId: value).isEmpty)
        #expect(CacheMaintenanceService.prunePluginOldVersions(pluginId: value, storage: storage).isEmpty)
        #expect(try Data(contentsOf: marker) == Data("keep".utf8))
    }

    @Test("Pruning retains selected and newest versions and leaves other directories alone")
    func prune() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        for version in ["1.0.0", "2.0.0", "3.0.0"] {
            try FileManager.default.createDirectory(at: storage.validatedPluginVersionDirectory(pluginId: "fixture.plugin", version: version), withIntermediateDirectories: true)
        }
        let other = try storage.validatedPluginVersionDirectory(pluginId: "source-b", version: "1.0.0")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let special = try storage.validatedPluginDirectory(pluginId: "fixture.plugin").appendingPathComponent("metadata")
        try FileManager.default.createDirectory(at: special, withIntermediateDirectories: true)
        let marker = special.appendingPathComponent("sentinel")
        try Data("keep".utf8).write(to: marker)
        let external = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let externalMarker = external.appendingPathComponent("sentinel")
        try Data("external".utf8).write(to: externalMarker)
        let link = try storage.validatedPluginDirectory(pluginId: "fixture.plugin").appendingPathComponent("0.1.0")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        try storage.setLastGoodVersion(pluginId: "fixture.plugin", version: "2.0.0")
        #expect(CacheMaintenanceService.prunePluginOldVersions(pluginId: "fixture.plugin", storage: storage) == ["1.0.0"])
        #expect(storage.listInstalledVersions(pluginId: "fixture.plugin").map(\.lastPathComponent).contains("0.1.0") == false)
        #expect(try Data(contentsOf: marker) == Data("keep".utf8))
        #expect(try Data(contentsOf: externalMarker) == Data("external".utf8))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test("Session migration skips installed, registered and current IDs")
    func migration() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        try FileManager.default.createDirectory(at: storage.validatedPluginVersionDirectory(pluginId: "source-a", version: "1.0.0"), withIntermediateDirectories: true)
        var metadata = ["source-a": "active", "source-b": "registered", "fixture.plugin": "current", "legacy": "metadata"]
        var secrets = ["source-a": "active-secret", "source-b": "registered-secret", "fixture.plugin": "current-secret", "legacy": "legacy-secret"]
        var migrated: [String] = []
        PlatformSessionManager.migrateLegacyPluginSessions(from: ["", " ", "source-a", "source-b", "fixture.plugin", "legacy"], to: "fixture.plugin", storage: storage, registeredPluginIDs: ["source-b"]) { old, new in
            migrated.append(old)
            metadata[new] = metadata.removeValue(forKey: old)
            secrets[new] = secrets.removeValue(forKey: old)
        }
        #expect(migrated == ["legacy"])
        #expect(metadata["source-a"] == "active" && metadata["source-b"] == "registered")
        #expect(secrets["source-a"] == "active-secret" && secrets["source-b"] == "registered-secret")
        #expect(metadata["fixture.plugin"] == "metadata" && secrets["fixture.plugin"] == "legacy-secret")
        #expect(metadata["legacy"] == nil && secrets["legacy"] == nil)
    }

    @Test("Legacy selection survives the first source and consent commit")
    func legacyState() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        try storage.ensureDirectories()
        let legacy = #"{"plugins":{"fixture.plugin":{"enabled":true,"pinnedVersion":"1.0.0","lastGoodVersion":"1.0.0"}}}"#
        try Data(legacy.utf8).write(to: storage.stateFileURL)
        let original = try #require(storage.loadState().plugins["fixture.plugin"])
        #expect(original.sourceURL == nil)
        #expect(original.approvedCredentialDomains == nil)
        #expect(original.approvedLoginRequired == nil)
        try storage.setLastGoodVersion(
            pluginId: "fixture.plugin", version: "2.0.0",
            sourceURL: "HTTPS://SOURCE-A.EXAMPLE.INVALID:443/catalog.json#ignored",
            approvedLoginRequired: true, approvedCredentialDomains: ["login.example.invalid"]
        )
        let committed = try #require(storage.loadState().plugins["fixture.plugin"])
        #expect(committed.pinnedVersion == original.pinnedVersion)
        #expect(committed.enabled == original.enabled)
        #expect(committed.lastGoodVersion == "2.0.0")
        #expect(committed.sourceURL == "https://source-a.example.invalid/catalog.json")
        #expect(committed.approvedCredentialDomains == ["login.example.invalid"])
        #expect(committed.approvedLoginRequired == true)
    }

    @Test("Login domains match complete labels", arguments: [("login.example.invalid", true), ("sub.login.example.invalid", true), ("LOGIN.EXAMPLE.INVALID", true), ("evil-login.example.invalid", false), ("login.example.invalid.other", false), ("", false)])
    func domains(_ host: String, _ expected: Bool) {
        #expect(ManifestLoginFlow.matchesWebDomain(host, allowedDomains: ["login.example.invalid"]) == expected)
    }
}

private func expectInvalidManifest(_ operation: () throws -> Void) {
    do {
        try operation()
        Issue.record("Invalid component was accepted")
    } catch LiveParsePluginError.invalidManifest {
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}
