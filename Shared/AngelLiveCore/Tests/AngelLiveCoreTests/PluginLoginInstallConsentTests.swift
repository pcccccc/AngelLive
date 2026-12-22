import Foundation
import Observation
import Testing
@testable import AngelLiveCore

@Suite("Plugin login declarations")
struct PluginLoginDeclarationTests {
    @Test("Catalog summaries and projected login declarations survive decoding", arguments: [
        (#"{}"#, false),
        (#"{"auth":{"required":true}}"#, true),
        (#"{"requiresLogin":true}"#, true),
        (#"{"auth":{"required":false},"loginFlow":{"kind":"webview"}}"#, true),
        (#"{"requiresLogin":false,"loginChallenge":{"kind":"qrcode"}}"#, true),
        (#"{"loginFlow":null,"loginChallenge":null,"auth":{"credentialKinds":["","  "]}}"#, false)
    ])
    func indexDeclaration(fields: String, expected: Bool) throws {
        var json = try #require(JSONSerialization.jsonObject(with: Data(fields.utf8)) as? [String: Any])
        json["pluginId"] = "fixture.plugin"
        json["version"] = "1.0.0"
        json["zipURL"] = "https://source-a.example.invalid/plugin.zip"
        json["sha256"] = String(repeating: "0", count: 64)
        let item = try JSONDecoder().decode(LiveParseRemotePluginItem.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(item.requiresLogin == expected)
        #expect(try JSONDecoder().decode(LiveParseRemotePluginItem.self, from: JSONEncoder().encode(item)) == item)
    }

    @Test("An optional credential kind requires consent in both the index and the manifest",
          arguments: ["cookie", "token", "client_credentials", "oauth_device_code", "fixture-credential"])
    func optionalCredential(_ kind: String) throws {
        let auth = ManifestAuth(required: false, credentialKinds: [kind])
        let manifest = LiveParsePluginManifest(pluginId: "fixture.plugin", version: "1.0.0", apiVersion: 1,
                                              liveTypes: ["fixture"], entry: "plugin.js", auth: auth)
        let item = LiveParseRemotePluginItem(pluginId: manifest.pluginId, version: manifest.version,
                                             zipURL: "https://source-a.example.invalid/plugin.zip", sha256: "", auth: auth)
        #expect(manifest.requiresLogin)
        #expect(item.requiresLogin)
    }
}

#if os(macOS)
// Use the host ZIP utility to exercise the real archive verifier, installer and
// version store. Each test owns its subscription files, preferences and runtime.
@Suite("Plugin installation consent")
@MainActor
struct PluginLoginInstallConsentTests {
    @Test("Streaming manager progress remains continuous until each outcome is published")
    func streamingManagerProgressObservation() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let items = try [fixture.archive("source-a", indexed: true), fixture.archive("source-b")]
        try fixture.publish(items)
        await fixture.manager.fetchAllSourceIndexes()
        let manager = fixture.manager
        let observer = BatchProgressObserver(manager: manager, ids: items.map(\.pluginId))
        observer.observe()
        let consent = ConsentRecorder { _ in true }
        manager.consentRequester = consent
        #expect(await manager.installPlugins(pluginIds: items.map(\.pluginId)) == items.count)
        observer.stop()

        let samples = observer.samples
        #expect(!samples.isEmpty)
        let fractions = samples.map(\.fraction)
        #expect(fractions == fractions.sorted())
        #expect(fractions.last == 1)
        #expect(samples.map(\.completed).contains(0))
        #expect(samples.map(\.completed).contains(1))
        #expect(samples.map(\.completed).contains(2))
        for item in items {
            var sawProgress = false
            for sample in samples {
                if sample.progress[item.pluginId] != nil { sawProgress = true }
                if sawProgress && sample.outcomes[item.pluginId] == nil {
                    #expect(sample.progress[item.pluginId] != nil)
                }
            }
            #expect(sawProgress)
            #expect(manager.installBatch.outcomes[item.pluginId] == .installed)
        }
        let descriptions = samples.map(\.description)
        #expect(descriptions.contains("等待确认登录插件…"))
        for item in items {
            let name = item.platformName!
            #expect(descriptions.contains { $0.hasPrefix("正在下载 \(name)（") && $0.hasSuffix("%）") })
            #expect(descriptions.contains("正在校验和解压 \(name)…"))
            #expect(descriptions.contains("正在启用 \(name)…"))
        }
    }

    enum BatchEntry: CaseIterable { case scoped, automatic, oneClick, staged }

    @Test("Streaming rejects indexed login plugins before staging the mixed catalog", arguments: BatchEntry.allCases)
    func rejectMixedBatch(entry: BatchEntry) async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let items = try fixture.mixedCatalog()
        try fixture.publish(items)
        await fixture.manager.fetchAllSourceIndexes()
        let candidates = fixture.manager.remotePlugins
        let expected = items.filter(\.requiresLogin)
            .map { LoginPluginEntry(pluginId: $0.pluginId, displayName: $0.platformName!) }
        #expect(candidates.filter(\.requiresLogin).count == 4)
        let consent = ConsentRecorder { reason in
            #expect(reason == .installingLoginPluginsBatch(plugins: expected))
            let bullets = LoginPluginEntry.batchMessage(for: expected).components(separatedBy: "\n").filter { $0.hasPrefix("• ") }
            #expect(bullets == expected.map { "• \($0.displayName)" })
            #expect(bullets.count == 4)
            #expect(fixture.manager.installBatch.isAwaitingConsent)
            #expect(candidates.allSatisfy { fixture.storage.listInstalledVersions(pluginId: $0.id).isEmpty })
            #expect(fixture.storage.loadState().plugins.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: fixture.staging.path) || (try? FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).isEmpty) == true)
            return false
        }
        let count: Int
        switch entry {
        case .scoped:
            fixture.manager.consentRequester = consent
            count = await fixture.manager.installPlugins(pluginIds: candidates.map(\.id), sourceURLs: [fixture.source.absoluteString])
        case .automatic:
            count = await fixture.manager.installAll(consentRequester: consent)
        case .oneClick:
            await PluginSourceSyncService().performOneClickInstall(
                pluginSourceManager: fixture.manager, pluginAvailability: fixture.availability, consentRequester: consent
            )
            count = fixture.manager.installBatch.successCount
        case .staged:
            count = await PluginSourceManager.runInstallBatch(
                fixture.manager.installBatch, candidates: candidates, updater: fixture.updater,
                pluginManager: fixture.runtime, consentRequester: consent, stagingRoot: fixture.staging
            )
        }
        #expect(count == 0)
        #expect(consent.reasons.count == 1)
        #expect(fixture.manager.installBatch.cancelledCount == candidates.count)
        for candidate in candidates {
            #expect(fixture.manager.installBatch.outcomes[candidate.id] == .cancelled)
        }
        #expect(candidates.allSatisfy { $0.installState == .notInstalled })
        #expect(candidates.allSatisfy { fixture.storage.listInstalledVersions(pluginId: $0.id).isEmpty })
        #expect(fixture.storage.loadState().plugins.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.staging.path))
        #expect(fixture.manager.installTotalCount == 0)
        #expect(candidates.filter(\.requiresLogin).map(\.id) == expected.map(\.pluginId))
    }

    @Test("Streaming asks separately for undeclared login manifests after installing approved plugins", arguments: [true, false])
    func mixedCatalogTwoStageConsent(approveDeferred: Bool) async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let items = try fixture.mixedCatalog()
        try fixture.publish(items)
        await fixture.manager.fetchAllSourceIndexes()
        let indexed = items.filter(\.requiresLogin)
        let deferred = items.filter { !$0.requiresLogin && $0.pluginId != "source-free" }
        let installedBeforeSecondPrompt = Set(([items[0]] + indexed).map(\.pluginId))
        var prompt = 0
        let consent = ConsentRecorder { reason in
            prompt += 1
            #expect(fixture.manager.installBatch.isAwaitingConsent)
            let expected = (prompt == 1 ? indexed : deferred).map {
                LoginPluginEntry(pluginId: $0.pluginId, displayName: $0.platformName!)
            }
            #expect(reason == .installingLoginPluginsBatch(plugins: expected))
            if prompt == 1 {
                #expect(fixture.storage.loadState().plugins.isEmpty)
                #expect(!FileManager.default.fileExists(atPath: fixture.staging.path))
                return true
            }
            #expect(Set(fixture.storage.loadState().plugins.keys) == installedBeforeSecondPrompt)
            for item in deferred {
                #expect(fixture.storage.listInstalledVersions(pluginId: item.pluginId).isEmpty)
            }
            #expect((try? FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).count) == deferred.count)
            return approveDeferred
        }
        let count = await PluginSourceManager.runInstallBatch(
            fixture.manager.installBatch, candidates: fixture.manager.remotePlugins, updater: fixture.updater,
            pluginManager: fixture.runtime, consentRequester: consent, stagingRoot: fixture.staging
        )
        #expect(prompt == 2)
        #expect(count == (approveDeferred ? 8 : 5))
        for item in items {
            let expected: PluginInstallBatch.Outcome = approveDeferred || installedBeforeSecondPrompt.contains(item.pluginId) ? .installed : .cancelled
            #expect(fixture.manager.installBatch.outcomes[item.pluginId] == expected)
        }
    }

    @Test("Per-plugin approval publishes immediately and a refusal skips only the current plugin",
          arguments: [true, false])
    func individualBatchConsent(approveIndexed: Bool) async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let indexed = try fixture.archive("source-a", indexed: true, flow: true)
        let deferred = try fixture.archive("source-b", challenge: true)
        let ordinary = try fixture.archive("source-c")
        let items = [indexed, deferred, ordinary]
        try fixture.publish(items)
        let manager = fixture.manager
        await manager.fetchAllSourceIndexes()
        let batch = manager.installBatch
        let consent = ConsentRecorder { reason in
            guard case .installingLoginPlugin(let id, _) = reason else {
                Issue.record("Each prompt must name exactly one plugin")
                return false
            }
            #expect(batch.currentPluginId == id)
            #expect(batch.isAwaitingConsent)
            #expect(fixture.storage.listInstalledVersions(pluginId: id).isEmpty)
            if id == indexed.pluginId {
                #expect(batch.outcomes.isEmpty)
                #expect(manager.installationProgress(for: id) == nil)
                return approveIndexed
            }
            #expect(id == deferred.pluginId)
            #expect(batch.outcomes[indexed.pluginId] == (approveIndexed ? .installed : .cancelled))
            #expect(fixture.storage.listInstalledVersions(pluginId: indexed.pluginId).count == (approveIndexed ? 1 : 0))
            #expect(manager.installationProgress(for: id) == .verifyingAndExtracting)
            return !approveIndexed
        }
        manager.consentRequester = consent
        defer { manager.consentRequester = nil }
        let count = await manager.installPlugins(pluginIds: items.map(\.pluginId), confirmLoginIndividually: true)

        #expect(count == 2)
        let expectedPrompts = try [indexed, deferred].map { item in
            let name = try #require(item.platformName)
            return PluginInstallConsentReason.installingLoginPlugin(pluginId: item.pluginId, displayName: name)
        }
        #expect(consent.reasons == expectedPrompts)
        #expect(batch.outcomes[deferred.pluginId] == (approveIndexed ? .cancelled : .installed))
        #expect(batch.outcomes[ordinary.pluginId] == .installed)
        #expect(batch.failedPluginIds.isEmpty)
        #expect(batch.cancelledCount == 1)
        #expect(!batch.isAwaitingConsent)
        #expect(!manager.isManagementBusy)
        for item in items {
            let id = item.pluginId
            #expect(manager.installationProgress(for: id) == nil)
            #expect((manager.installedVersion(for: id) != nil) == (batch.outcomes[id] == .installed))
        }
    }

    @Test("Declining staged login clears the catalog item before the next prompt")
    func declinedManifestReleasesCatalogItem() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let staged = try fixture.archive("source-a", flow: true)
        let next = try fixture.archive("source-b", indexed: true)
        try fixture.publish([staged, next])
        let manager = fixture.manager
        await manager.fetchAllSourceIndexes()
        let item = try #require(manager.remotePlugins.first { $0.id == staged.pluginId })
        let consent = ConsentRecorder { reason in
            guard case .installingLoginPlugin(let id, _) = reason else {
                Issue.record("Expected one prompt for each login plugin")
                return false
            }
            if id == staged.pluginId { return false }
            #expect(id == next.pluginId)
            #expect(manager.installBatch.outcomes[item.id] == .cancelled)
            #expect(manager.installationProgress(for: item.id) == nil)
            #expect(manager.managementActionState(for: item.id, remote: item) == .install)
            #expect(item.installState == .notInstalled)
            return true
        }
        manager.consentRequester = consent
        defer { manager.consentRequester = nil }
        let count = await manager.installPlugins(pluginIds: [item.id, next.pluginId], confirmLoginIndividually: true)
        #expect(count == 1)
        #expect(consent.reasons.count == 2)
        #expect(manager.installBatch.outcomes[next.pluginId] == .installed)
    }

    @Test("Stopping during an individual prompt cancels the rest of the queue")
    func stopDuringIndividualConsent() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let items = try [fixture.archive("source-a"), fixture.archive("source-b", flow: true), fixture.archive("source-c")]
        try fixture.publish(items)
        let manager = fixture.manager
        await manager.fetchAllSourceIndexes()
        var operation: Task<Int, Never>?
        let consent = ConsentRecorder { _ in
            #expect(manager.installBatch.currentPluginId == "source-b")
            operation?.cancel()
            return true
        }
        manager.consentRequester = consent
        defer { manager.consentRequester = nil }
        let installation = Task {
            await manager.installPlugins(pluginIds: items.map(\.pluginId), confirmLoginIndividually: true)
        }
        operation = installation
        let count = await installation.value
        #expect(count == 1)
        #expect(consent.reasons.count == 1)
        #expect(manager.installBatch.outcomes == ["source-a": .installed, "source-b": .cancelled, "source-c": .cancelled])
        #expect(manager.installedVersion(for: "source-b") == nil)
        #expect(manager.installedVersion(for: "source-c") == nil)
        #expect(!manager.isManagementBusy)
    }

    @Test("Manager reports staged login plugins as active work, not queued rows")
    func managerReportsDeferredProgress() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let free = try fixture.archive("source-free")
        let deferred = try fixture.archive("source-a", flow: true)
        try fixture.publish([free, deferred])
        await fixture.manager.fetchAllSourceIndexes()
        let manager = fixture.manager
        let consent = ConsentRecorder { _ in
            #expect(manager.installBatch.isAwaitingConsent)
            #expect(manager.activeBatchTotalCount == 2)
            #expect(manager.activeBatchCompletedCount == 1)
            #expect(manager.activeBatchCurrentPluginId == nil)
            #expect(manager.installationProgress(for: deferred.pluginId) == .verifyingAndExtracting)
            #expect(!manager.isWaitingForInstallation(for: deferred.pluginId))
            #expect(manager.activeBatchProgressFraction > 0.5 && manager.activeBatchProgressFraction <= 1)
            #expect(manager.activeBatchStageDescription == "等待确认登录插件…")
            return true
        }
        manager.consentRequester = consent
        #expect(await manager.installPlugins(pluginIds: [free.pluginId, deferred.pluginId]) == 2)
        #expect(consent.reasons.count == 1)
        #expect(manager.installationProgress(for: deferred.pluginId) == nil)
    }

    enum InstallAllEntry { case noArguments, explicitRequester, oneClick }

    @Test("Install-all with the skip policy continues after login denial and stops on task cancellation", arguments: [
        (InstallAllEntry.noArguments, false, false),
        (.noArguments, true, false),
        (.noArguments, false, true),
        (.explicitRequester, false, false),
        (.oneClick, false, false)
    ])
    func installAllSkippingDeclinedLogin(entry: InstallAllEntry, hasInstalledPlugins: Bool, cancelTask: Bool) async throws {
        let fixture = try CatalogFixture(hasInstalledPlugins: hasInstalledPlugins)
        defer { fixture.cleanUp() }
        let indexed = try fixture.archive("source-a", indexed: true)
        let free = try fixture.archive("source-free")
        let manifestOnly = try fixture.archive("source-b", flow: true)
        try fixture.publish([indexed, free, manifestOnly])
        await fixture.manager.fetchAllSourceIndexes()

        let loginEntries = [indexed, manifestOnly].map {
            LoginPluginEntry(pluginId: $0.pluginId, displayName: $0.platformName!)
        }
        let consent = ConsentRecorder { _ in
            if cancelTask { withUnsafeCurrentTask { $0?.cancel() } }
            return false
        }
        let count: Int
        switch entry {
        case .noArguments:
            fixture.manager.consentRequester = consent
            count = await Task { await fixture.manager.installAll() }.value
        case .explicitRequester:
            count = await fixture.manager.installAll(consentRequester: consent)
        case .oneClick:
            await PluginSourceSyncService().performOneClickInstall(
                pluginSourceManager: fixture.manager, pluginAvailability: fixture.availability, consentRequester: consent
            )
            count = fixture.manager.installBatch.successCount
        }

        #expect(consent.reasons == [.installingLoginPluginsBatch(plugins: loginEntries)])
        #expect(count == (cancelTask ? 0 : 1))
        #expect(fixture.manager.installBatch.outcomes == [
            indexed.pluginId: .cancelled, free.pluginId: cancelTask ? .cancelled : .installed,
            manifestOnly.pluginId: .cancelled
        ])
        let expectedInstalledIds = cancelTask ? [] : [free.pluginId]
        #expect(Set(fixture.storage.loadState().plugins.keys) == Set(expectedInstalledIds))
        for item in fixture.manager.remotePlugins {
            let installed = expectedInstalledIds.contains(item.id)
            #expect(item.installState == (installed ? .installed : .notInstalled))
            let versions = fixture.storage.listInstalledVersions(pluginId: item.id).map(\.lastPathComponent)
            #expect(versions == (installed ? [free.version] : []))
        }
    }

    @Test("An index-only login list longer than four installs after one approval")
    func approveIndexOnlyBatch() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let ids = ["source-a", "source-b", "source-c", "source-d", "source-e", "source-f"]
        let items = try ids.map { try fixture.archive($0, indexed: true) }
        try fixture.publish(items + [items[0]])
        await fixture.manager.fetchAllSourceIndexes()
        let expected = items.map { LoginPluginEntry(pluginId: $0.pluginId, displayName: $0.platformName!) }
        let consent = ConsentRecorder { reason in
            #expect(reason == .installingLoginPluginsBatch(plugins: expected))
            #expect(LoginPluginEntry.batchMessage(for: expected).contains("以下 6 个"))
            #expect(fixture.storage.loadState().plugins.isEmpty)
            return true
        }
        fixture.manager.consentRequester = consent
        #expect(await fixture.manager.installAll() == ids.count)
        #expect(consent.reasons.count == 1)
        let availability = fixture.availability
        await availability.checkAvailability()
        #expect(availability.loginRequiredInstalledPluginIds.isEmpty)
        for item in fixture.manager.remotePlugins {
            #expect(item.installState == .installed)
            #expect(fixture.storage.loadState().plugins[item.id]?.lastGoodVersion == item.item.version)
            #expect(availability.requiresLogin(for: item.id, remote: item))
        }
    }

    @Test("Installed login metadata follows the effective manifest and only consults a matching catalog version")
    func effectiveInstalledManifest() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let item = try fixture.archive("fixture.plugin", auth: ManifestAuth(credentialKinds: ["token"]))
        let remote = RemotePluginDisplayItem(item: item)
        let consent = ConsentRecorder { _ in true }
        fixture.manager.consentRequester = consent
        #expect(await fixture.manager.installPlugin(remote))
        #expect(consent.reasons.count == 1)
        let availability = fixture.availability
        await availability.checkAvailability()
        #expect(availability.requiresLogin(for: item.pluginId))
        let older = try fixture.archive(item.pluginId, version: "0.9.0")
        _ = try await fixture.updater.install(item: older)
        try fixture.runtime.pin(pluginId: item.pluginId, version: older.version)
        await availability.checkAvailability()
        #expect(!availability.requiresLogin(for: item.pluginId, remote: remote))
        #expect(!availability.requiresLogin(for: "source-other", remote: remote))
    }

    @Test("Individual installs confirm index-only and manifest-only declarations before publication", arguments: [true, false])
    func individualInstall(indexed: Bool) async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let item = try fixture.archive("source-a", indexed: indexed, challenge: !indexed)
        let candidate = RemotePluginDisplayItem(item: item)
        let consent = ConsentRecorder { reason in
            #expect(reason == .installingLoginPlugin(pluginId: item.pluginId, displayName: candidate.displayName))
            #expect(fixture.storage.listInstalledVersions(pluginId: item.pluginId).isEmpty)
            return false
        }
        fixture.manager.consentRequester = consent
        #expect(await !fixture.manager.installPlugin(candidate))
        #expect(consent.reasons.count == 1)
        #expect(candidate.installState == .notInstalled)
        #expect(candidate.requiresLogin)
        #expect(fixture.storage.loadState().plugins.isEmpty)
        #expect(fixture.storage.listInstalledVersions(pluginId: item.pluginId).isEmpty)
    }

    @Test("Cancelling an input before validation leaves the subscriptions and displayed catalog unchanged")
    func cancelledSourceInput() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        try fixture.publish([fixture.archive("source-a")])
        let manager = fixture.manager
        await manager.fetchAllSourceIndexes()
        let subscriptions = manager.sourceURLs
        let original = try #require(manager.remotePlugins.first)
        let input = fixture.root.appendingPathComponent("cancelled.json").absoluteString
        let submission = Task { @MainActor in await manager.addSourceOrDetectPlaylist(input) }
        submission.cancel()
        #expect(await submission.value == .sources([]))
        let pluginInput = Task { @MainActor in await manager.addSourceFromInput(input) }
        pluginInput.cancel()
        #expect(await pluginInput.value.isEmpty)
        #expect(manager.sourceURLs == subscriptions)
        #expect(manager.remotePlugins.first === original)
        #expect(manager.health(for: input) == .unknown)
        #expect(manager.errorMessage == nil)
        #expect(!manager.isManagementBusy)
    }

    @Test("Adding a source can restore the ordered catalog without re-fetching or duplicating plugins")
    func mergeLoadedCatalogs() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let first = try fixture.archive("source-a")
        let additions = try [fixture.archive("source-b"), fixture.archive("source-c")]
        let newSource = fixture.root.appendingPathComponent("added.json")
        try fixture.publish([first])
        try fixture.publish([first] + additions, to: newSource)
        let manager = fixture.manager
        await manager.fetchAllSourceIndexes()
        let original = try #require(manager.remotePlugins.first)
        let result = await manager.addSourceOrDetectPlaylist(newSource.absoluteString)
        try #require(result == .sources([newSource.absoluteString]))
        #expect(manager.sourceURLs.last == newSource.absoluteString)
        let added = manager.remotePlugins
        #expect(added.first !== original)
        // Empty the files to distinguish a snapshot merge from a second download.
        try fixture.publish([])
        try fixture.publish([], to: newSource)

        await manager.refreshCatalogFromLoadedSources()
        #expect(manager.remotePlugins.first === added.first)
        await manager.refreshCatalogFromLoadedSources(displaysAllSources: true)
        #expect(manager.remotePlugins.map(\.id) == [first.pluginId] + additions.map(\.pluginId))
        #expect(manager.remotePlugins.first === original)
        #expect(manager.remotePlugins.last === added.last)
        #expect(!manager.isManagementBusy)
    }

    @Test("A same-version republish refreshes scoped, displayed and latest metadata while preserving source priority")
    func refreshMetadata() async throws {
        let fixture = try CatalogFixture()
        defer { fixture.cleanUp() }
        let initial = try fixture.archive("fixture.plugin")
        let revised = LiveParseRemotePluginItem(pluginId: initial.pluginId, version: initial.version,
                                               zipURL: initial.zipURL, sha256: initial.sha256, requiresLogin: true)
        try fixture.publish([initial])
        try fixture.publish([revised], to: fixture.otherSource)
        await fixture.manager.fetchAllSourceIndexes()
        let first = try #require(fixture.manager.remotePlugins.first)
        #expect(!first.requiresLogin)
        #expect(fixture.manager.latestRemoteItemsByPluginId[first.id]?.requiresLogin == false)
        #expect(fixture.manager.catalogPlugins(forSourceURLs: [fixture.otherSource.absoluteString]).first?.requiresLogin == true)

        try fixture.publish([initial], to: fixture.otherSource)
        await fixture.manager.refreshAvailableUpdates()
        #expect(fixture.manager.remotePlugins.first === first)
        #expect(fixture.manager.catalogPlugins(forSourceURLs: [fixture.otherSource.absoluteString]).first?.requiresLogin == false)

        try fixture.publish([revised])
        #expect(await fixture.manager.refreshSource(fixture.source.absoluteString))
        let refreshed = try #require(fixture.manager.remotePlugins.first)
        #expect(fixture.manager.catalogPlugins(forSourceURLs: [fixture.source.absoluteString]).first === refreshed)
        #expect(refreshed.requiresLogin)
        #expect(fixture.manager.latestRemoteItemsByPluginId[first.id]?.requiresLogin == true)
        try fixture.publish([initial])
        await fixture.manager.refreshAvailableUpdates()
        #expect(fixture.manager.remotePlugins.first?.requiresLogin == false)
        #expect(fixture.manager.latestRemoteItemsByPluginId[first.id]?.requiresLogin == false)
    }
}

@MainActor
private final class BatchProgressObserver {
    struct Sample {
        let fraction: Double
        let completed: Int
        let progress: [String: PluginInstallationProgress]
        let outcomes: [String: PluginInstallBatch.Outcome]
        let description: String
    }

    private let manager: PluginSourceManager
    private let ids: [String]
    private var active = true
    private(set) var samples: [Sample] = []

    init(manager: PluginSourceManager, ids: [String]) {
        self.manager = manager
        self.ids = ids
    }

    func observe() {
        guard active else { return }
        withObservationTracking {
            let running = manager.installBatch.isRunning
            _ = manager.installBatch.isAwaitingConsent
            let progress = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                manager.installationProgress(for: id).map { (id, $0) }
            })
            let sample = Sample(fraction: manager.activeBatchProgressFraction,
                                completed: manager.activeBatchCompletedCount,
                                progress: progress, outcomes: manager.installBatch.outcomes,
                                description: manager.activeBatchStageDescription)
            if running { samples.append(sample) }
        } onChange: { [weak self] in
            // All observed state is main-actor isolated; Observation calls onChange synchronously before mutation.
            MainActor.assumeIsolated { self?.observe() }
        }
    }

    func stop() { active = false }
}

@MainActor
private final class ConsentRecorder: PluginInstallConsentRequesting {
    private(set) var reasons: [PluginInstallConsentReason] = []
    let decide: (PluginInstallConsentReason) -> Bool

    init(_ decide: @escaping (PluginInstallConsentReason) -> Bool) { self.decide = decide }

    func requestConsent(reason: PluginInstallConsentReason) async -> Bool {
        reasons.append(reason)
        return decide(reason)
    }
}

@MainActor
private struct CatalogFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = UUID().uuidString
    let defaults: UserDefaults
    let storage: LiveParsePluginStorage
    let runtime: LiveParsePluginManager
    let updater: LiveParsePluginUpdater
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let source: URL
    let otherSource: URL
    var staging: URL { root.appendingPathComponent("staging") }

    init(hasInstalledPlugins: Bool = true) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        source = root.appendingPathComponent("index.json")
        otherSource = root.appendingPathComponent("second.json")
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set([source.absoluteString, otherSource.absoluteString], forKey: "AngelLive.PluginSource.URLs")
        storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("installed"))
        let session = URLSession(configuration: .ephemeral)
        let runtime = LiveParsePluginManager(storage: storage, session: session)
        self.runtime = runtime
        availability = PluginAvailabilityService(initialInstalledPluginIds: [], pluginManager: { runtime })
        updater = LiveParsePluginUpdater(storage: storage, session: session)
        manager = PluginSourceManager(
            pluginManager: runtime, defaults: defaults, syncSourceChanges: false,
            hasInstalledPlugins: { hasInstalledPlugins }
        )
        try publish([], to: otherSource)
    }

    func mixedCatalog() throws -> [LiveParseRemotePluginItem] {
        try [
            archive("source-free"),
            archive("source-a", indexed: true), archive("source-b", indexed: true),
            archive("source-c", indexed: true), archive("source-d", indexed: true),
            archive("source-flow", flow: true), archive("source-challenge", challenge: true),
            archive("source-credential", auth: ManifestAuth(required: false, credentialKinds: ["token"]))
        ]
    }

    func archive(_ id: String, version: String = "1.0.0", indexed: Bool = false, flow: Bool = false, challenge: Bool = false,
                 auth: ManifestAuth? = nil) throws -> LiveParseRemotePluginItem {
        let manifest = LiveParsePluginManifest(
            pluginId: id, version: version, apiVersion: 1, displayName: "Plugin \(id)",
            liveTypes: [id], entry: "plugin.js", auth: auth,
            loginFlow: flow ? ManifestLoginFlow(loginURL: "https://login.example.invalid", cookieDomains: [], authSignalCookies: []) : nil,
            loginChallenge: challenge ? ManifestLoginChallenge(kind: .qrcode) : nil
        )
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        try Data("var LiveParsePlugin = { apiVersion: 1 };".utf8).write(to: directory.appendingPathComponent(manifest.entry))
        let url = root.appendingPathComponent("\(id)-\(version).zip")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = directory
        zip.arguments = ["-q", url.path, "manifest.json", manifest.entry]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        return LiveParseRemotePluginItem(
            pluginId: id, version: manifest.version, platformName: manifest.displayName,
            zipURL: url.absoluteString, sha256: updater.sha256Hex(try Data(contentsOf: url)),
            auth: indexed ? ManifestAuth(required: true) : nil
        )
    }

    func publish(_ items: [LiveParseRemotePluginItem], to url: URL? = nil) throws {
        let index = LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: items)
        try JSONEncoder().encode(index).write(to: url ?? source, options: .atomic)
    }

    func cleanUp() {
        runtime.session.invalidateAndCancel()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}
#endif
