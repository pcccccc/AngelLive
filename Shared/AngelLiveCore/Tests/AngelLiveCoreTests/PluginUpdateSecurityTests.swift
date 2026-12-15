import Foundation
import os
import Testing
@testable import AngelLiveCore

@Suite("Plugin update path and session security")
struct PluginUpdatePathSecurityTests {
    @Test("Invalid path components are rejected at every input boundary", arguments: ["", ".", "..", "../", " ", " a", "a ", "a/b", "a\\b", "a\n", "a\u{0000}", "a\u{0001}b"])
    func invalidComponents(_ value: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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

#if os(macOS)
@Suite("Plugin update activation security")
@MainActor
struct PluginUpdateSecurityTests {
    @Test("Legacy login installations adopt their sole publisher and persist the narrowed permission",
          arguments: [true, false], [true, false])
    func adoptLegacyLogin(indexed: Bool, singleSource: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["example.invalid"])
        _ = try await f.updater.install(item: initial)
        if singleSource {
            f.manager.removeSource(f.otherSource.absoluteString)
        } else {
            try FileManager.default.removeItem(at: f.otherSource)
            try f.storage.saveState(.init(plugins: [initial.pluginId: .init(lastGoodVersion: initial.version)]))
        }
        try f.runtime.reload()
        let update = try f.archive(version: "2.0.0", domains: ["sub.example.invalid"], indexed: indexed)
        try f.publish([update], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        f.manager.consentRequester = recorder
        #expect(f.manager.canAttemptSilentUpdate(for: update.pluginId))
        #expect(await f.manager.updateAllPlugins(pluginIds: [update.pluginId], allowInteractiveConsent: false) == 1)
        let record = try #require(f.storage.loadState().plugins[update.pluginId])
        #expect(record.lastGoodVersion == update.version)
        #expect(record.sourceURL == f.source.absoluteString)
        #expect(record.approvedLoginRequired == true)
        #expect(record.approvedCredentialDomains == ["sub.example.invalid"])
        #expect(recorder.count == 0)
    }

    @Test("Legacy installs require consent when subscribed publishers compete",
          arguments: [true, false], [true, false])
    func ambiguousLegacyLogin(indexed: Bool, competitorOffline: Bool) async throws {
        try await checkUnboundLogin(indexed: indexed, competitorOffline: competitorOffline, legacy: true)
    }

    @Test("Source-free API installs retain their login approval until publisher selection is confirmed",
          arguments: [true, false], [true, false])
    func unboundAPIInstall(indexed: Bool, competitorOffline: Bool) async throws {
        try await checkUnboundLogin(indexed: indexed, competitorOffline: competitorOffline, legacy: false)
    }

    private func checkUnboundLogin(indexed: Bool, competitorOffline: Bool, legacy: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        if legacy {
            _ = try await f.updater.install(item: initial)
        } else {
            let installConsent = SecurityConsent()
            installConsent.allow = true
            f.manager.consentRequester = installConsent
            try #require(await f.manager.installPlugin(RemotePluginDisplayItem(item: initial)))
            #expect(installConsent.count == 1)
            let approval = try #require(f.storage.loadState().plugins[initial.pluginId])
            #expect(approval.sourceURL == nil)
            #expect(approval.approvedLoginRequired == true)
            #expect(approval.approvedCredentialDomains == ["login.example.invalid"])
        }
        let before = f.storage.loadState().plugins[initial.pluginId]
        let update = try f.archive(version: "2.0.0", domains: ["login.example.invalid"], indexed: indexed)
        try f.publish([update], at: f.source)
        try f.publish([initial], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        if competitorOffline {
            try FileManager.default.removeItem(at: f.otherSource)
            await f.manager.fetchAllSourceIndexes()
        }
        let recorder = SecurityConsent()
        recorder.allow = true
        f.manager.consentRequester = recorder
        if indexed { #expect(!f.manager.canAttemptSilentUpdate(for: update.pluginId)) }
        #expect(await f.manager.updateAllPlugins(pluginIds: [update.pluginId], allowInteractiveConsent: false) == 0)
        #expect(f.manager.installedVersion(for: update.pluginId) == initial.version)
        #expect(f.storage.loadState().plugins[update.pluginId] == before)
        #expect(recorder.count == 0)
        #expect(await f.manager.updatePlugin(pluginId: update.pluginId))
        #expect(recorder.count == 1)
        #expect(f.storage.loadState().plugins[update.pluginId]?.sourceURL == f.source.absoluteString)
    }

    @Test("Matching catalog archives authorize only the current release",
          arguments: [true, false], [true, false])
    func matchingCatalogArchives(indexed: Bool, legacy: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let domains = ["login.example.invalid"]
        let initial = try f.archive(version: "1.0.0", domains: domains)
        let id = initial.pluginId
        if legacy {
            _ = try await f.updater.install(item: initial)
        } else {
            try f.publish([initial], at: f.source)
            try f.publish([initial], at: f.otherSource)
            await f.manager.fetchAllSourceIndexes()
            let consent = SecurityConsent()
            consent.allow = true
            f.manager.consentRequester = consent
            try #require(await f.manager.installPlugin(RemotePluginDisplayItem(item: initial)))
            #expect(consent.count == 1)
            let record = try #require(f.storage.loadState().plugins[id])
            #expect(record.sourceURL == nil)
        }

        let update = try f.archive(version: "2.0.0", domains: domains, indexed: indexed)
        let mirror = LiveParseRemotePluginItem(pluginId: id, version: update.version, zipURL: update.zipURL,
                                               sha256: update.sha256.uppercased(), requiresLogin: indexed)
        let extra = try f.archive(id: "fixture.extra", version: "1.0.0")
        try f.publish([update], at: f.source)
        try f.publish([initial, extra, mirror], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        let consent = SecurityConsent()
        f.manager.consentRequester = consent
        #expect(f.manager.canAttemptSilentUpdate(for: id))
        try #require(await f.manager.updateAllPlugins(pluginIds: [id], allowInteractiveConsent: false) == 1)
        let record = try #require(f.storage.loadState().plugins[id])
        #expect(record.sourceURL == nil)
        #expect(record.lastGoodVersion == update.version)
        #expect(record.approvedLoginRequired == true)
        #expect(record.approvedCredentialDomains == domains)
        #expect(consent.count == 0)

        let next = try f.archive(version: "3.0.0", domains: domains, indexed: indexed)
        try f.publish([next], at: f.source)
        try f.publish([next], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        try FileManager.default.removeItem(at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        #expect(await f.manager.updateAllPlugins(pluginIds: [id], allowInteractiveConsent: false) == 0)
        #expect(f.storage.loadState().plugins[id] == record)

        let alternate = try f.archive(version: next.version, domains: domains, indexed: indexed,
                                      script: "var LiveParsePlugin = { apiVersion: 1, revision: 2 };")
        #expect(alternate.sha256 != next.sha256)
        try f.publish([next, alternate], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        if indexed { #expect(!f.manager.canAttemptSilentUpdate(for: id)) }
        #expect(await f.manager.updateAllPlugins(pluginIds: [id], allowInteractiveConsent: false) == 0)
        #expect(f.storage.loadState().plugins[id] == record)
        #expect(consent.count == 0)
        consent.allow = true
        #expect(await f.manager.updatePlugin(pluginId: id))
        #expect(consent.count == 1)
        #expect(f.storage.loadState().plugins[id]?.sourceURL == f.source.absoluteString)
    }

    @Test("Approving broader login permissions for a mirrored archive leaves its publisher unbound")
    func mirrorCredentialExpansion() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.install(item: initial)
        let expanded = ["login.example.invalid", "other.example.invalid"]
        let update = try f.archive(version: "2.0.0", domains: expanded, indexed: true)
        try f.publish([update], at: f.source)
        try f.publish([update], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        let consent = SecurityConsent()
        consent.allow = true
        f.manager.consentRequester = consent
        #expect(await !f.manager.updatePlugin(pluginId: initial.pluginId, allowInteractiveConsent: false))
        #expect(consent.count == 0)
        #expect(f.manager.installedVersion(for: initial.pluginId) == initial.version)
        #expect(await f.manager.updatePlugin(pluginId: initial.pluginId))
        let approval = try #require(f.storage.loadState().plugins[initial.pluginId])
        #expect(approval.sourceURL == nil)
        #expect(approval.approvedCredentialDomains == expanded)
        #expect(consent.count == 1)
    }

    @Test("Matching catalog declarations with malformed digests do not authorize login updates",
          arguments: ["", String(repeating: "1", count: 63), String(repeating: "g", count: 64)])
    func malformedCatalogDigest(_ digest: String) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.install(item: initial)
        let update = LiveParseRemotePluginItem(pluginId: initial.pluginId, version: "2.0.0",
                                               zipURL: initial.zipURL, sha256: digest, requiresLogin: true)
        try f.publish([update], at: f.source)
        try f.publish([update], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        #expect(!f.manager.canAttemptSilentUpdate(for: initial.pluginId))
    }

    @Test("A legacy login installation keeps its adopted publisher when another subscribed catalog returns",
          arguments: [true, false])
    func adoptedPublisherRemainsBound(indexed: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let domains = ["login.example.invalid"]
        let initial = try f.archive(version: "1.0.0", domains: domains)
        _ = try await f.updater.install(item: initial)
        let id = initial.pluginId
        let update = try f.archive(version: "2.0.0", domains: domains, indexed: indexed)
        try f.publish([update], at: f.source)
        try FileManager.default.removeItem(at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        let consent = SecurityConsent()
        f.manager.consentRequester = consent
        #expect(await f.manager.updateAllPlugins(pluginIds: [id], allowInteractiveConsent: false) == 1)
        let adopted = try #require(f.storage.loadState().plugins[id])
        #expect(adopted.sourceURL == f.source.absoluteString)
        #expect(adopted.lastGoodVersion == update.version)
        #expect(adopted.approvedLoginRequired == true)
        #expect(adopted.approvedCredentialDomains == domains)

        let later = try f.archive(version: "3.0.0", domains: domains, indexed: indexed)
        try f.publish([later], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        #expect(f.manager.latestVersion(for: id) == update.version)
        #expect(await f.manager.updateAllPlugins(pluginIds: [id], allowInteractiveConsent: false) == 0)
        try FileManager.default.removeItem(at: f.source)
        await f.manager.fetchAllSourceIndexes()
        #expect(await !f.manager.updatePlugin(pluginId: id))
        #expect(f.storage.loadState().plugins[id] == adopted)
        f.manager.removeSource(f.source.absoluteString)
        #expect(await !f.manager.updatePlugin(pluginId: id, allowInteractiveConsent: false))
        #expect(consent.count == 0)
        #expect(await !f.manager.updatePlugin(pluginId: id))
        #expect(consent.count == 1)
        #expect(f.storage.loadState().plugins[id] == adopted)
        consent.allow = true
        #expect(await f.manager.updatePlugin(pluginId: id))
        #expect(consent.count == 2)
        #expect(f.storage.loadState().plugins[id]?.sourceURL == f.otherSource.absoluteString)
        #expect(f.storage.loadState().plugins[id]?.lastGoodVersion == later.version)
    }

    @Test("Disabled installations retain their login permissions and remain disabled", arguments: [true, false])
    func disabledInstallation(approvedLogin: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.install(item: initial)
        let id = initial.pluginId
        try f.storage.saveState(.init(plugins: [id: .init(lastGoodVersion: initial.version, enabled: false,
                                                          approvedLoginRequired: approvedLogin)]))
        try f.runtime.reload()
        let update = try f.archive(version: "2.0.0", domains: ["login.example.invalid"], indexed: true)
        try f.publish([update], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        #expect(f.manager.canAttemptSilentUpdate(for: id) == approvedLogin)
        #expect(await f.manager.updatePlugin(pluginId: id, allowInteractiveConsent: false) == approvedLogin)
        let record = try #require(f.storage.loadState().plugins[id])
        #expect(!record.enabled)
        #expect(record.lastGoodVersion == (approvedLogin ? update.version : initial.version))
    }

    @Test("Disabled installations use the pinned manifest when checking login permission")
    func disabledPinnedManifest() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let pinned = try f.archive(version: "1.0.0")
        _ = try await f.updater.install(item: pinned)
        let unpinned = try f.archive(version: "1.1.0", domains: ["example.invalid"])
        _ = try await f.updater.install(item: unpinned)
        let id = pinned.pluginId
        let record = LiveParsePluginState.PluginRecord(pinnedVersion: pinned.version, lastGoodVersion: unpinned.version,
                                                      enabled: false, sourceURL: f.source.absoluteString, approvedLoginRequired: true)
        try f.storage.saveState(.init(plugins: [id: record]))
        try f.runtime.reload()
        let update = try f.archive(version: "2.0.0", domains: ["example.invalid"], indexed: true)
        try f.publish([update], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        #expect(!f.manager.canAttemptSilentUpdate(for: id))
        #expect(await !f.manager.updatePlugin(pluginId: id, allowInteractiveConsent: false))
        #expect(f.storage.loadState().plugins[id] == record)
    }

    @Test("A bound publisher can narrow its credential domain to a child label only", arguments: [true, false])
    func narrowedDomain(childLabel: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.installAndActivate(item: initial, manager: f.runtime, sourceURL: f.source.absoluteString)
        let domain = childLabel ? "sub.login.example.invalid" : "evil-login.example.invalid"
        let update = try f.archive(version: "2.0.0", domains: [domain], indexed: true)
        try f.publish([update], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        #expect(f.manager.canAttemptSilentUpdate(for: update.pluginId))
        #expect(await f.manager.updateAllPlugins(pluginIds: [update.pluginId], allowInteractiveConsent: false) == (childLabel ? 1 : 0))
        let expectedDomain = childLabel ? domain : "login.example.invalid"
        #expect(f.storage.loadState().plugins[update.pluginId]?.approvedCredentialDomains == [expectedDomain])
    }

    @Test("Credential scope must be covered by both the installed manifest and the persisted approval",
          arguments: [([], ["example.invalid"]), (["example.invalid"], []),
                      (["login.example.invalid"], ["example.invalid"]), (["example.invalid"], ["login.example.invalid"])])
    func domainApproval(active: [String], approved: [String]) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: active, auth: ManifestAuth(required: true))
        _ = try await f.updater.installAndActivate(item: initial, manager: f.runtime, sourceURL: f.source.absoluteString)
        try f.runtime.setLastGoodVersion(pluginId: initial.pluginId, version: initial.version, approvedCredentialDomains: approved)
        let update = try f.archive(version: "2.0.0", domains: ["other.example.invalid"])
        try f.publish([update], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        recorder.allow = true
        f.manager.consentRequester = recorder
        #expect(await !f.manager.updatePlugin(pluginId: update.pluginId, allowInteractiveConsent: false))
        #expect(recorder.count == 0)
        #expect(f.manager.installedVersion(for: update.pluginId) == initial.version)
        #expect(await f.manager.updatePlugin(pluginId: update.pluginId))
        #expect(recorder.count == 1)
    }

    @Test("Individual install binds only a matching archive from a uniquely identifiable publisher", arguments: [true, false])
    func individualInstallOwnership(matching: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let item = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        let published = matching ? item : try f.archive(version: "1.1.0")
        try f.publish([published], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        recorder.allow = true
        f.manager.consentRequester = recorder
        #expect(await f.manager.installPlugin(RemotePluginDisplayItem(item: item)))
        #expect(recorder.count == 1)
        #expect(f.storage.loadState().plugins[item.pluginId]?.sourceURL == (matching ? f.source.absoluteString : nil))
    }

    @Test("Mismatched archive identity is rejected by direct and manager update paths", arguments: [true, false])
    func mismatch(idMismatch: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        try await f.installInitial()
        let before = try f.snapshot()
        let archive = try f.archive(id: idMismatch ? "source-b" : "fixture.plugin", version: idMismatch ? "2.0.0" : "0.9.0")
        let indexed = LiveParseRemotePluginItem(pluginId: "fixture.plugin", version: "2.0.0", zipURL: archive.zipURL, sha256: archive.sha256)
        let archivedDirectory = try f.storage.validatedPluginVersionDirectory(pluginId: archive.pluginId, version: archive.version)
        #expect(!FileManager.default.fileExists(atPath: archivedDirectory.path))
        do {
            _ = try await f.updater.install(item: indexed)
            Issue.record("Mismatched archive unexpectedly installed")
        } catch LiveParsePluginError.installFailed(let reason) {
            #expect(reason == "Archive manifest does not match the catalog entry")
        }
        #expect(!FileManager.default.fileExists(atPath: archivedDirectory.path))
        try FileManager.default.createDirectory(at: archivedDirectory, withIntermediateDirectories: true)
        let archivedMarker = archivedDirectory.appendingPathComponent("plugin.js")
        try Data("existing".utf8).write(to: archivedMarker)
        do {
            _ = try await f.updater.installAndActivate(item: indexed, manager: f.runtime)
            Issue.record("Mismatched archive unexpectedly activated")
        } catch LiveParsePluginError.installFailed(let reason) {
            #expect(reason == "Archive manifest does not match the catalog entry")
        }
        #expect(try Data(contentsOf: archivedMarker) == Data("existing".utf8))
        #expect(try f.snapshot() == before)
        try f.publish([indexed], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin"))
        #expect(f.manager.errorMessage?.contains("Archive manifest does not match the catalog entry") == true)
        #expect(try Data(contentsOf: archivedMarker) == Data("existing".utf8))
        #expect(try f.snapshot() == before)
    }

    @Test("Same-version replacement preserves bytes and state when consent or smoke fails", arguments: [true, false])
    func rollback(declined: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        try await f.installInitial()
        let before = try f.snapshot()
        let replacement = try f.archive(version: "1.0.0", script: "var LiveParsePlugin = { apiVersion: 1, changed: true };")
        do {
            _ = try await f.updater.installAndActivate(item: replacement, smokeFunction: declined ? "" : "missingSmokeFunction", manager: f.runtime, afterInstallConsent: { _ in !declined })
            Issue.record("Rejected replacement unexpectedly activated")
        } catch PluginInstallConsentError.userDeclined {
            #expect(declined)
        } catch LiveParsePluginError.invalidReturnValue(let reason) {
            #expect(!declined && reason == "Missing function: missingSmokeFunction")
        }
        #expect(try f.snapshot() == before)
    }

    @Test("Expanded login requires consent for single and batch updates", arguments: [true, false])
    func consent(batch: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        try await f.installInitial()
        let before = try f.snapshot()
        let item = try f.archive(version: "2.0.0", domains: ["login.example.invalid"])
        try f.publish([item], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        f.manager.consentRequester = recorder
        #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin", allowInteractiveConsent: false))
        #expect(recorder.count == 0)
        #expect(try f.snapshot() == before)
        if batch {
            #expect(await f.manager.updateAllPlugins(pluginIds: ["fixture.plugin"]) == 0)
        } else {
            #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin"))
        }
        #expect(recorder.count == 1)
        #expect(try f.snapshot() == before)
        recorder.allow = true
        if batch {
            #expect(await f.manager.updateAllPlugins(pluginIds: ["fixture.plugin"]) == 1)
        } else {
            #expect(await f.manager.updatePlugin(pluginId: "fixture.plugin"))
        }
        #expect(recorder.count == 2)
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.lastGoodVersion == "2.0.0")
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.approvedCredentialDomains?.contains("login.example.invalid") == true)
    }

    @Test("Failure to commit a same-version replacement restores the previous directory")
    func failedCommitRestoresBackup() async throws {
        let fixture = try SecurityCatalog()
        defer { fixture.cleanUp() }
        try await fixture.installInitial()
        let before = try fixture.snapshot()
        let script = "var LiveParsePlugin = { apiVersion: 1, revision: 2 };"
        let replacement = try fixture.archive(version: "1.0.0", script: script)
        let staging = fixture.root.appendingPathComponent("staging")
        let manifest = try await fixture.updater.install(item: replacement, stagingDirectory: staging)
        var reachedCommit = false
        do {
            try LiveParsePluginInstaller.placeExtractedPlugin(
                at: staging, manifest: manifest, storage: fixture.storage, replacingExisting: true
            ) { installed in
                reachedCommit = true
                #expect(try Data(contentsOf: installed.appendingPathComponent("plugin.js")) == Data(script.utf8))
                throw CocoaError(.fileWriteNoPermission)
            }
            Issue.record("A failed commit unexpectedly succeeded")
        } catch CocoaError.fileWriteNoPermission {
            #expect(reachedCommit)
        }
        #expect(try fixture.snapshot() == before)
        #expect(fixture.storage.listInstalledVersions(pluginId: manifest.pluginId).map(\.lastPathComponent) == [manifest.version])
    }

    @Test("Adding a credential domain requires renewed consent", arguments: [true, false])
    func expandedDomains(legacy: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        if legacy {
            _ = try await f.updater.install(item: initial)
            try f.storage.saveState(.init(plugins: [initial.pluginId: .init(lastGoodVersion: initial.version)]))
            try f.runtime.reload()
            try f.publish([initial], at: f.otherSource)
        } else {
            _ = try await f.updater.installAndActivate(item: initial, manager: f.runtime, sourceURL: f.source.absoluteString)
        }
        let before = try f.snapshot()
        let update = try f.archive(version: "2.0.0", domains: ["login.example.invalid", "other.example.invalid"])
        try f.publish([update], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        f.manager.consentRequester = recorder
        #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin", allowInteractiveConsent: false))
        #expect(recorder.count == 0)
        #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin"))
        #expect(recorder.count == 1)
        #expect(try f.snapshot() == before)
        recorder.allow = true
        #expect(await f.manager.updatePlugin(pluginId: "fixture.plugin"))
        let approvedDomains = try #require(f.storage.loadState().plugins["fixture.plugin"]?.approvedCredentialDomains)
        #expect(approvedDomains.contains("other.example.invalid"))
    }

    @Test("Bound source wins until removed and source transfer requires approval")
    func sourceBinding() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        try f.publish([initial], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        recorder.allow = true
        f.manager.consentRequester = recorder
        #expect(await f.manager.installPlugins(pluginIds: ["fixture.plugin"], sourceURLs: [f.source.absoluteString]) == 1)
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.sourceURL == f.source.absoluteString)
        #expect(recorder.count == 1)
        let own = try f.archive(version: "2.0.0", domains: ["login.example.invalid"])
        let other = try f.archive(version: "3.0.0", domains: ["login.example.invalid"])
        try f.publish([own], at: f.source)
        try f.publish([other], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes()
        #expect(f.manager.latestRemoteItemsByPluginId["fixture.plugin"]?.version == "2.0.0")
        recorder.allow = false
        #expect(await f.manager.updatePlugin(pluginId: "fixture.plugin", allowInteractiveConsent: false))
        #expect(recorder.count == 1)
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.lastGoodVersion == "2.0.0")
        f.manager.removeSource(f.source.absoluteString)
        #expect(f.manager.latestRemoteItemsByPluginId["fixture.plugin"]?.version == "3.0.0")
        let before = try f.snapshot(version: "2.0.0")
        #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin"))
        #expect(recorder.count == 2)
        #expect(try f.snapshot(version: "2.0.0") == before)
        recorder.allow = true
        #expect(await f.manager.updatePlugin(pluginId: "fixture.plugin"))
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.sourceURL == f.otherSource.absoluteString)
    }

    @Test("Unavailable bound source does not transfer ownership to a healthy source")
    func unavailableOwner() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        try await f.installInitial()
        let update = try f.archive(version: "2.0.0")
        try f.publish([update], at: f.otherSource)
        try FileManager.default.removeItem(at: f.source)
        await f.manager.fetchAllSourceIndexes()
        #expect(f.manager.latestRemoteItemsByPluginId["fixture.plugin"] == nil)
        #expect(await !f.manager.updatePlugin(pluginId: "fixture.plugin"))
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.lastGoodVersion == "1.0.0")
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.sourceURL == f.source.absoluteString)
    }

    @Test("A silent update cannot transfer even a login-free plugin to a different publisher")
    func sourceTransferWithoutLogin() async throws {
        let fixture = try SecurityCatalog()
        defer { fixture.cleanUp() }
        try await fixture.installInitial()
        let update = try fixture.archive(version: "2.0.0")
        try fixture.publish([update], at: fixture.otherSource)
        fixture.manager.removeSource(fixture.source.absoluteString)
        await fixture.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        recorder.allow = true
        fixture.manager.consentRequester = recorder
        #expect(await !fixture.manager.updatePlugin(pluginId: update.pluginId, allowInteractiveConsent: false))
        #expect(recorder.count == 0)
        #expect(fixture.storage.loadState().plugins[update.pluginId]?.lastGoodVersion == "1.0.0")
        #expect(await fixture.manager.updatePlugin(pluginId: update.pluginId))
        #expect(recorder.count == 1)
        #expect(fixture.storage.loadState().plugins[update.pluginId]?.sourceURL == fixture.otherSource.absoluteString)
    }

    @Test("Removing a source respects known owners and unknown catalog coverage")
    func removeSourceOwnership() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        for (id, owner) in [("source-a", f.source.absoluteString as String?), ("source-b", f.otherSource.absoluteString as String?), ("fixture.plugin", nil)] {
            let directory = try f.storage.validatedPluginVersionDirectory(pluginId: id, version: "1.0.0")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try f.storage.setLastGoodVersion(pluginId: id, version: "1.0.0", sourceURL: owner)
        }
        // The remaining source has never been fetched, so its coverage is unknown.
        await f.manager.removeSourceAndAssociatedPlugins(f.source.absoluteString)
        #expect(f.storage.listInstalledVersions(pluginId: "source-a").isEmpty)
        #expect(!f.storage.listInstalledVersions(pluginId: "source-b").isEmpty)
        #expect(!f.storage.listInstalledVersions(pluginId: "fixture.plugin").isEmpty)
    }

    @Test("Playlist error diagnostics omit the subscription path and original response")
    func diagnosticRedaction() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let marker = UUID().uuidString
        let stream = try #require(URL(string: "https://source-a.example.invalid/\(marker)?token=\(marker)"))
        let subscription = f.root.appendingPathComponent(marker)
        try Data("#EXTM3U\n#EXTINF:-1,Fixture\n\(stream.absoluteString)".utf8).write(to: subscription)
        #expect(LiveParsePluginUpdater.redactedOrigin(for: stream) == "https://source-a.example.invalid")
        do {
            _ = try await f.updater.fetchIndex(url: subscription)
            Issue.record("Playlist unexpectedly decoded as a plugin catalog")
        } catch LiveParsePluginIndexFetchError.nonJSONResponse(let diagnostics) {
            #expect(diagnostics.isPlaylist)
            #expect(diagnostics.bodyPreview.isEmpty)
            #expect(!diagnostics.logDescription.contains(marker))
            #expect(!diagnostics.url.absoluteString.contains(marker))
        }
    }

    @Test("Publisher identity groups release and test channels on the same origin while isolating other origins and repository tenants")
    func publisherIdentityGrouping() {
        let official = "https://source-a.example.invalid/s/release-feed.json"
        let testFeed = "HTTPS://SOURCE-A.EXAMPLE.INVALID:443/test/s/test-feed.json#frag"
        let competitor = "https://source-b.example.invalid/test/s/test-feed.json"
        #expect(LiveParsePluginStorage.isSamePublisher(official, testFeed))
        #expect(!LiveParsePluginStorage.isSamePublisher(official, competitor))

        let repoRelease = "https://raw.githubusercontent.com/owner-a/repo-a/main/release.json"
        let repoTest = "https://raw.githubusercontent.com/owner-a/repo-a/test/canary.json"
        let otherTenant = "https://raw.githubusercontent.com/owner-b/repo-b/main/release.json"
        #expect(LiveParsePluginStorage.isSamePublisher(repoRelease, repoTest))
        #expect(!LiveParsePluginStorage.isSamePublisher(repoRelease, otherTenant))
    }

    @Test("A higher-version test feed on the same publisher origin overrides an installed release plugin and upgrades back when release advances")
    func sameOriginTestChannelOverridesOfficialAndUpgradesBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        let officialURL = "https://source-a.example.invalid/s/official.json"
        let testURL = "https://source-a.example.invalid/test/s/canary.json"
        let competitorURL = "https://source-b.example.invalid/s/competitor.json"

        let storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("installed"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PublisherChannelURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            PublisherChannelURLProtocol.reset()
        }

        let runtime = LiveParsePluginManager(storage: storage, session: session)
        let updater = LiveParsePluginUpdater(storage: storage, session: session)

        func makeArchive(version: String) throws -> (item: LiveParseRemotePluginItem, zipData: Data) {
            let dir = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let flow = ManifestLoginFlow(loginURL: "https://login.example.invalid", cookieDomains: ["login.example.invalid"], authSignalCookies: [])
            let manifest = LiveParsePluginManifest(
                pluginId: "fixture.plugin", version: version, apiVersion: 1,
                liveTypes: ["fixture"], entry: "plugin.js", loginFlow: flow
            )
            try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
            try Data("var LiveParsePlugin = { apiVersion: 1, v: '\(version)' };".utf8).write(to: dir.appendingPathComponent("plugin.js"))
            let zipFile = root.appendingPathComponent("\(UUID().uuidString).zip")
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = dir
            zip.arguments = ["-q", zipFile.path, "manifest.json", "plugin.js"]
            try zip.run()
            zip.waitUntilExit()
            try #require(zip.terminationStatus == 0)
            let zipData = try Data(contentsOf: zipFile)
            let remoteURL = "https://source-a.example.invalid/packages/\(version).zip"
            let item = LiveParseRemotePluginItem(
                pluginId: "fixture.plugin", version: version,
                zipURL: remoteURL, sha256: updater.sha256Hex(zipData), requiresLogin: true
            )
            return (item, zipData)
        }

        let release206 = try makeArchive(version: "2.0.6")
        let test207 = try makeArchive(version: "2.0.7")
        let competitor300 = try makeArchive(version: "3.0.0")
        let release208 = try makeArchive(version: "2.0.8")

        for archive in [release206, test207, competitor300, release208] {
            PublisherChannelURLProtocol.setResponse(url: try #require(archive.item.zipURL), statusCode: 200, data: archive.zipData)
        }
        func indexData(_ items: [LiveParseRemotePluginItem]) throws -> Data {
            try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: items))
        }

        PublisherChannelURLProtocol.setResponse(url: officialURL, statusCode: 200, data: try indexData([release206.item]))
        PublisherChannelURLProtocol.setResponse(url: testURL, statusCode: 200, data: try indexData([test207.item]))
        PublisherChannelURLProtocol.setResponse(url: competitorURL, statusCode: 200, data: try indexData([competitor300.item]))

        defaults.set([officialURL, competitorURL], forKey: "AngelLive.PluginSource.URLs")
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)
        let consent = SecurityConsent()
        consent.allow = true
        manager.consentRequester = consent

        await manager.fetchAllSourceIndexes()
        #expect(await manager.installPlugins(pluginIds: ["fixture.plugin"], sourceURLs: [officialURL]) == 1)
        #expect(manager.installedVersion(for: "fixture.plugin") == "2.0.6")
        #expect(storage.loadState().plugins["fixture.plugin"]?.sourceURL == officialURL)
        // Cross-origin competitor at 3.0.0 must still be ignored while official publisher is subscribed.
        #expect(!manager.hasUpdate(for: "fixture.plugin"))
        #expect(manager.latestVersion(for: "fixture.plugin") == "2.0.6")

        // Subscribing to the same-origin test feed (2.0.7) immediately surfaces 2.0.6 -> 2.0.7 update.
        let added = await manager.addSourceFromInput(testURL)
        #expect(added == [testURL])
        await manager.fetchAllSourceIndexes()
        #expect(manager.hasUpdate(for: "fixture.plugin"))
        #expect(manager.latestVersion(for: "fixture.plugin") == "2.0.7")
        #expect(manager.latestSourceURL(for: "fixture.plugin") == testURL)
        #expect(manager.canAttemptSilentUpdate(for: "fixture.plugin"))

        let consentBeforeTestUpdate = consent.count
        #expect(await manager.updatePlugin(pluginId: "fixture.plugin"))
        #expect(consent.count == consentBeforeTestUpdate)
        #expect(manager.installedVersion(for: "fixture.plugin") == "2.0.7")
        #expect(!manager.hasUpdate(for: "fixture.plugin"))

        // If the temporary test feed later expires (404) and official advances to 2.0.8, official seamlessly upgrades it.
        PublisherChannelURLProtocol.setResponse(url: testURL, statusCode: 404, data: Data())
        PublisherChannelURLProtocol.setResponse(url: officialURL, statusCode: 200, data: try indexData([release208.item]))
        await manager.fetchAllSourceIndexes()
        #expect(manager.hasUpdate(for: "fixture.plugin"))
        #expect(manager.latestVersion(for: "fixture.plugin") == "2.0.8")
        #expect(await manager.updatePlugin(pluginId: "fixture.plugin", allowInteractiveConsent: false))
        #expect(manager.installedVersion(for: "fixture.plugin") == "2.0.8")

        // Removing the test feed with includesAssociatedPlugins=true keeps fixture.plugin because officialURL still covers it.
        manager.removeSource(testURL, includesAssociatedPlugins: true)
        #expect(manager.installedVersion(for: "fixture.plugin") == "2.0.8")
    }
}

private final class PublisherChannelURLProtocol: URLProtocol {
    private static let responses = OSAllocatedUnfairLock(initialState: [String: (statusCode: Int, data: Data)]())

    static func setResponse(url: String, statusCode: Int, data: Data) {
        responses.withLock { $0[url] = (statusCode, data) }
    }

    static func reset() {
        responses.withLock { $0.removeAll() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let entry = Self.responses.withLock { $0[url.absoluteString] }
        let status = entry?.statusCode ?? 404
        let data = entry?.data ?? Data()
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class SecurityConsent: PluginInstallConsentRequesting {
    var allow = false
    private(set) var count = 0
    func requestConsent(reason: PluginInstallConsentReason) async -> Bool {
        count += 1
        return allow
    }
}

@MainActor
private struct SecurityCatalog {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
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
                 auth: ManifestAuth? = nil, script: String = "var LiveParsePlugin = { apiVersion: 1 };") throws -> LiveParseRemotePluginItem {
        let directory = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let flow = domains.first.map { ManifestLoginFlow(loginURL: "https://\($0)", cookieDomains: domains, authSignalCookies: []) }
        let manifest = LiveParsePluginManifest(pluginId: id, version: version, apiVersion: 1, liveTypes: ["fixture"], entry: "plugin.js", auth: auth, loginFlow: flow)
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        try Data(script.utf8).write(to: directory.appendingPathComponent("plugin.js"))
        let zipURL = root.appendingPathComponent("\(UUID().uuidString).zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = directory
        zip.arguments = ["-q", zipURL.path, "manifest.json", "plugin.js"]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        return LiveParseRemotePluginItem(pluginId: id, version: version, zipURL: zipURL.absoluteString,
                                         sha256: updater.sha256Hex(try Data(contentsOf: zipURL)), requiresLogin: indexed)
    }

    func installInitial() async throws {
        let item = try archive(version: "1.0.0")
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
#endif
