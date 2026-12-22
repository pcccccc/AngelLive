#if os(macOS)
import Foundation
import os
import Testing
@testable import AngelLiveCore

extension PluginUpdateSecurityTests {
    @Test("Disabled installations retain their login permissions and remain disabled", arguments: [true, false])
    func disabledInstallation(approvedLogin: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.install(item: initial)
        let id = initial.pluginId
        try f.storage.saveState(.init(plugins: [id: .init(lastGoodVersion: initial.version, enabled: false,
                                                          approvedLoginRequired: approvedLogin)]))
        try f.runtime.reload()
        let update = try await f.archive(version: "2.0.0", domains: ["login.example.invalid"], indexed: true)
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
        let pinned = try await f.archive(version: "1.0.0")
        _ = try await f.updater.install(item: pinned)
        let unpinned = try await f.archive(version: "1.1.0", domains: ["example.invalid"])
        _ = try await f.updater.install(item: unpinned)
        let id = pinned.pluginId
        let record = LiveParsePluginState.PluginRecord(pinnedVersion: pinned.version, lastGoodVersion: unpinned.version,
                                                      enabled: false, sourceURL: f.source.absoluteString, approvedLoginRequired: true)
        try f.storage.saveState(.init(plugins: [id: record]))
        try f.runtime.reload()
        let update = try await f.archive(version: "2.0.0", domains: ["example.invalid"], indexed: true)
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
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.installAndActivate(item: initial, manager: f.runtime, sourceURL: f.source.absoluteString)
        let domain = childLabel ? "sub.login.example.invalid" : "evil-login.example.invalid"
        let update = try await f.archive(version: "2.0.0", domains: [domain], indexed: true)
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
        let initial = try await f.archive(version: "1.0.0", domains: active, auth: ManifestAuth(required: true))
        _ = try await f.updater.installAndActivate(item: initial, manager: f.runtime, sourceURL: f.source.absoluteString)
        try f.runtime.setLastGoodVersion(pluginId: initial.pluginId, version: initial.version, approvedCredentialDomains: approved)
        let update = try await f.archive(version: "2.0.0", domains: ["other.example.invalid"])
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
        let item = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        let published = matching ? item : try await f.archive(version: "1.1.0")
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
        let archive = try await f.archive(id: idMismatch ? "source-b" : "fixture.plugin", version: idMismatch ? "2.0.0" : "0.9.0")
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
        let replacement = try await f.archive(version: "1.0.0", script: "var LiveParsePlugin = { apiVersion: 1, changed: true };")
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
        let item = try await f.archive(version: "2.0.0", domains: ["login.example.invalid"])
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
        let replacement = try await fixture.archive(version: "1.0.0", script: script)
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
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        if legacy {
            _ = try await f.updater.install(item: initial)
            try f.storage.saveState(.init(plugins: [initial.pluginId: .init(lastGoodVersion: initial.version)]))
            try f.runtime.reload()
            try f.publish([initial], at: f.otherSource)
        } else {
            _ = try await f.updater.installAndActivate(item: initial, manager: f.runtime, sourceURL: f.source.absoluteString)
        }
        let before = try f.snapshot()
        let update = try await f.archive(version: "2.0.0", domains: ["login.example.invalid", "other.example.invalid"])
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
}
#endif
