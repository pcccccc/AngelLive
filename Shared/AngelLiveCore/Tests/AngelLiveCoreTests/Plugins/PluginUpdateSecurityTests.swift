import Foundation
import os
import Testing
@testable import AngelLiveCore

#if os(macOS)
@Suite("Plugin update activation security")
@MainActor
struct PluginUpdateSecurityTests {
    @Test("Legacy login installations adopt their sole publisher and persist the narrowed permission",
          arguments: [true, false], [true, false])
    func adoptLegacyLogin(indexed: Bool, singleSource: Bool) async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try await f.archive(version: "1.0.0", domains: ["example.invalid"])
        _ = try await f.updater.install(item: initial)
        if singleSource {
            f.manager.removeSource(f.otherSource.absoluteString)
        } else {
            try FileManager.default.removeItem(at: f.otherSource)
            try f.storage.saveState(.init(plugins: [initial.pluginId: .init(lastGoodVersion: initial.version)]))
        }
        try f.runtime.reload()
        let update = try await f.archive(version: "2.0.0", domains: ["sub.example.invalid"], indexed: indexed)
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
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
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
        let update = try await f.archive(version: "2.0.0", domains: ["login.example.invalid"], indexed: indexed)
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
        let initial = try await f.archive(version: "1.0.0", domains: domains)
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

        let update = try await f.archive(version: "2.0.0", domains: domains, indexed: indexed)
        let mirror = LiveParseRemotePluginItem(pluginId: id, version: update.version, zipURL: update.zipURL,
                                               sha256: update.sha256.uppercased(), requiresLogin: indexed)
        let extra = try await f.archive(id: "fixture.extra", version: "1.0.0")
        try f.publish([update], at: f.source)
        try f.publish([initial, extra, mirror], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes(force: true)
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

        let next = try await f.archive(version: "3.0.0", domains: domains, indexed: indexed)
        try f.publish([next], at: f.source)
        try f.publish([next], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes(force: true)
        try FileManager.default.removeItem(at: f.otherSource)
        await f.manager.fetchAllSourceIndexes(force: true)
        #expect(await f.manager.updateAllPlugins(pluginIds: [id], allowInteractiveConsent: false) == 0)
        #expect(f.storage.loadState().plugins[id] == record)

        let alternate = try await f.archive(version: next.version, domains: domains, indexed: indexed,
                                      script: "var LiveParsePlugin = { apiVersion: 1, revision: 2 };")
        #expect(alternate.sha256 != next.sha256)
        try f.publish([next, alternate], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes(force: true)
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
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        _ = try await f.updater.install(item: initial)
        let expanded = ["login.example.invalid", "other.example.invalid"]
        let update = try await f.archive(version: "2.0.0", domains: expanded, indexed: true)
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
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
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
        let initial = try await f.archive(version: "1.0.0", domains: domains)
        _ = try await f.updater.install(item: initial)
        let id = initial.pluginId
        let update = try await f.archive(version: "2.0.0", domains: domains, indexed: indexed)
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

        let later = try await f.archive(version: "3.0.0", domains: domains, indexed: indexed)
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
}
#endif
