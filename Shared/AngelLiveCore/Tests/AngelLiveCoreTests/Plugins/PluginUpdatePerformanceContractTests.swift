import Foundation
import Observation
import os
import Testing
@testable import AngelLiveCore

@Suite("Plugin update performance contracts", .serialized)
struct PluginUpdatePerformanceContractTests {
    @Test("built-in discovery indexes only valid bundle locations and reuses immutable manifests",
          arguments: [false, true])
    func bundledIndex(folderMode: Bool) throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let bundleURL = root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        #if os(macOS)
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        #else
        let contents = bundleURL
        let resources = contents
        #endif
        let localized = resources.appendingPathComponent("en.lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: localized, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "fixture.\(UUID().uuidString)", "CFBundlePackageType": "BNDL"]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        let flatName = "lp_plugin_fixture_manifest.json"
        try Data("invalid".utf8).write(to: localized.appendingPathComponent(flatName))
        let file: URL
        if folderMode {
            let folder = resources.appendingPathComponent("Plugins/fixture.plugin/1.0.0", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            file = folder.appendingPathComponent("manifest.json")
            try Data("invalid".utf8).write(to: resources.appendingPathComponent(flatName))
        } else {
            file = resources.appendingPathComponent(flatName)
            let external = root.appendingPathComponent("external.json")
            try Data("invalid".utf8).write(to: external)
            try FileManager.default.createSymbolicLink(at: resources.appendingPathComponent("lp_plugin_link_manifest.json"),
                                                       withDestinationURL: external)
        }
        let manifest = LiveParsePluginManifest(pluginId: "fixture.plugin", version: "1.0.0", apiVersion: 1,
                                               liveTypes: ["fixture.plugin"], entry: "plugin.js")
        try JSONEncoder().encode(manifest).write(to: file)
        let bundle = try #require(Bundle(url: bundleURL))
        let entries = BuiltInPluginIndex.entries(in: bundle)
        #expect(entries.count == 1)
        let first = try #require(entries.first)
        #expect(try first.manifest.get().pluginId == manifest.pluginId)
        try Data("edited-after-index".utf8).write(to: file)
        let storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("sandbox"))
        let manager = LiveParsePluginManager(storage: storage, bundle: bundle)
        let selected = try manager.resolveManifest(pluginId: manifest.pluginId)
        #expect(selected.manifest.version == manifest.version)
        #expect(selected.location == .builtIn)
    }

    @Test("manifest capability reads follow same-path republishing and explicit invalidation")
    func capabilityRevisions() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = root.appendingPathComponent("manifest.json")
        try Data(#"{"capabilities":{"vod":"available"}}"#.utf8).write(to: manifest)
        #expect(PlatformCapability.selectedStatus(.vod, manifestURL: manifest).isSupported)
        try Data(#"{"capabilities":{"vod":"unavailable"}}"#.utf8).write(to: manifest)
        LiveParsePluginStorage.bumpMutationRevision()
        #expect(!PlatformCapability.selectedStatus(.vod, manifestURL: manifest).isSupported)
        try Data(#"{"capabilities":{"vod":"partial"}}"#.utf8).write(to: manifest)
        PlatformCapability.invalidateCache()
        #expect(PlatformCapability.selectedStatus(.vod, manifestURL: manifest).isSupported)
    }

    @Test("batch uninstall reserves each plugin once, preserves a busy plugin, and reloads once")
    @MainActor
    func asyncBatchUninstall() async throws {
        let root = temporaryDirectoryURL()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        for id in ["fixture.plugin", "source-a", "source-b"] {
            let directory = try storage.validatedPluginVersionDirectory(pluginId: id, version: "1.0.0")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try storage.setLastGoodVersion(pluginId: id, version: "1.0.0")
        }
        let runtime = LiveParsePluginManager(storage: storage)
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)
        let revision = runtime.currentStateRevision
        let reserved = try LiveParsePluginInstaller.reserve(pluginId: "source-b", storage: storage)
        defer { LiveParsePluginInstaller.release(reserved) }
        let removed = await manager.uninstallPluginsAsync(pluginIds: ["fixture.plugin", "source-a", "source-a", "source-b"])
        #expect(removed == ["fixture.plugin", "source-a"])
        #expect(runtime.currentStateRevision == revision + 1)
        #expect(Set(storage.loadState().plugins.keys) == ["source-b"])
        #expect(manager.installedVersion(for: "fixture.plugin") == nil)
        #expect(manager.installedVersion(for: "source-a") == nil)
        #expect(manager.installedVersion(for: "source-b") == "1.0.0")
        #expect(manager.errorMessage?.contains("安装或更新") == true)
        #expect(!manager.isManagementBusy)
    }

    @Test("Manifest selection matches runtime resolution across pin, last-good, reload, and disable without executing JS")
    func manifestSelection() throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let manager = LiveParsePluginManager(storage: storage)

        func write(_ version: String, name: String) throws {
            let dir = storage.pluginVersionDirectory(pluginId: "fixture.plugin", version: version)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let manifest = LiveParsePluginManifest(
                pluginId: "fixture.plugin",
                version: version,
                apiVersion: 1,
                displayName: name,
                liveTypes: ["fixture"],
                entry: "plugin.js"
            )
            try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
            try Data("throw new Error('entry must not execute');".utf8).write(to: dir.appendingPathComponent("plugin.js"))
        }

        try write("1.0.0", name: "First")
        try write("2.0.0", name: "Second")
        #expect(try manager.resolveManifest(pluginId: "fixture.plugin").manifest.version == "2.0.0")

        try manager.pin(pluginId: "fixture.plugin", version: "1.0.0")
        #expect(try manager.resolveManifest(pluginId: "fixture.plugin").manifest.version == "1.0.0")

        try manager.unpin(pluginId: "fixture.plugin")
        #expect(try manager.resolveManifest(pluginId: "fixture.plugin").manifest.version == "2.0.0")

        // Stale lastGood below the highest installed version must not shadow a newer version, matching resolve().
        try manager.setLastGoodVersion(pluginId: "fixture.plugin", version: "1.0.0")
        #expect(try manager.resolveManifest(pluginId: "fixture.plugin").manifest.version == "2.0.0")
        #expect(try manager.resolve(pluginId: "fixture.plugin").manifest.version == "2.0.0")

        try manager.setLastGoodVersion(pluginId: "fixture.plugin", version: "2.0.0")
        #expect(try manager.resolveManifest(pluginId: "fixture.plugin").manifest.version == "2.0.0")

        try write("2.0.0", name: "Revised")
        try manager.reload()
        #expect(try manager.resolveManifest(pluginId: "fixture.plugin").manifest.displayName == "Revised")

        var state = storage.loadState()
        state.plugins["fixture.plugin", default: .init()].enabled = false
        try storage.saveState(state)
        try manager.reload()
        #expect {
            try manager.resolveManifest(pluginId: "fixture.plugin")
        } throws: { error in
            if case LiveParsePluginError.pluginNotFound = error { return true }
            return false
        }
    }

    @Test("Incremental availability refresh invalidates only updated runtimes and publishes no empty refresh")
    @MainActor
    func incrementalRuntimeRefresh() async throws {
        let root = temporaryDirectoryURL()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let manager = LiveParsePluginManager(storage: storage)
        let updatedID = "fixture.plugin.\(UUID().uuidString.lowercased())"
        let unchangedID = "source-b"
        for id in [updatedID, unchangedID] {
            let directory = storage.pluginVersionDirectory(pluginId: id, version: "1.0.0")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let manifest = LiveParsePluginManifest(
                pluginId: id, version: "1.0.0", apiVersion: 1, displayName: id,
                liveTypes: [id], entry: "plugin.js"
            )
            try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
            try Data("var LiveParsePlugin = { apiVersion: 1 };".utf8).write(to: directory.appendingPathComponent("plugin.js"))
        }

        let availability = PluginAvailabilityService(
            initialInstalledPluginIds: [updatedID, unchangedID], pluginManager: { manager }
        )
        let updated = try manager.resolve(pluginId: updatedID).runtime
        let unchanged = try manager.resolve(pluginId: unchangedID).runtime
        let revision = availability.catalogRevision

        await availability.refreshAfterPluginUpdates(updatedPluginIds: [])
        #expect(availability.catalogRevision == revision)
        #expect(try manager.resolve(pluginId: updatedID).runtime === updated)

        await availability.refreshAfterPluginUpdates(updatedPluginIds: [updatedID, updatedID])
        #expect(availability.catalogRevision == revision + 1)
        #expect(try manager.resolve(pluginId: updatedID).runtime !== updated)
        #expect(try manager.resolve(pluginId: unchangedID).runtime === unchanged)
    }

    @Test("Download progress is quantized to 2% steps, monotonic, and preserves discrete phases")
    @MainActor
    func progress() async {
        let store = PluginInstallationProgressStore()
        let id = "fixture.plugin"
        store.report(.downloading(0.021), for: id)
        #expect(store.values[id] == .downloading(0.02))
        await confirmation(expectedCount: 0) { changed in
            _ = withObservationTracking { store.values[id] } onChange: { changed() }
            store.report(.downloading(0.039), for: id)
        }
        #expect(store.values[id] == .downloading(0.02))
        store.report(.downloading(0.40), for: id)
        store.report(.downloading(0.25), for: id)
        #expect(store.values[id] == .downloading(0.40))
        store.report(.downloading(0.58), for: id)
        #expect(store.values[id] == .downloading(0.58))
        store.report(.downloading(nil), for: id)
        #expect(store.values[id] == .downloading(nil))
        store.report(.downloading(1.2), for: id)
        #expect(store.values[id] == .downloading(1))
        store.report(.verifyingAndExtracting, for: id)
        #expect(store.values[id] == .verifyingAndExtracting)
        store.report(.activating, for: id)
        #expect(store.values[id] == .activating)
        store.clear(for: id)
        #expect(store.values[id] == nil)
    }

    @Test("Concurrent source refreshes preserve sourceURLs priority even when a secondary source responds first")
    @MainActor
    func concurrentSourcePriority() async throws {
        let root = temporaryDirectoryURL()
        let suite = UUID().uuidString
        defer {
            OrderedCatalogURLProtocol.reset()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let sourceA = "https://source-a.example.invalid/index.json"
        let sourceB = "https://source-b.example.invalid/index.json"
        let sourceC = "https://source-c.example.invalid/index.json"

        let itemA = LiveParseRemotePluginItem(
            pluginId: "fixture.plugin",
            version: "1.0.0",
            platformName: "Primary Source Name",
            zipURL: "https://source-a.example.invalid/plugin.zip",
            sha256: String(repeating: "a", count: 64)
        )
        let itemB = LiveParseRemotePluginItem(
            pluginId: "fixture.plugin",
            version: "1.0.0",
            platformName: "Secondary Source Name",
            zipURL: "https://source-b.example.invalid/plugin.zip",
            sha256: String(repeating: "b", count: 64)
        )
        let dataA = try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: [itemA]))
        let dataB = try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: [itemB]))

        OrderedCatalogURLProtocol.configure(
            primaryURL: sourceA,
            primaryData: dataA,
            secondaryURL: sourceB,
            secondaryData: dataB,
            failingURL: sourceC
        )

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OrderedCatalogURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set([sourceA, sourceB, sourceC], forKey: "AngelLive.PluginSource.URLs")
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let runtime = LiveParsePluginManager(storage: storage, session: session)
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)

        await manager.fetchAllSourceIndexes()
        #expect(manager.remotePlugins.first?.displayName == "Primary Source Name")
        #expect(manager.latestRemoteItemsByPluginId["fixture.plugin"]?.platformName == "Primary Source Name")
        #expect(manager.health(for: sourceA) == .healthy(pluginCount: 1))
        #expect(manager.health(for: sourceB) == .healthy(pluginCount: 1))
        #expect(manager.health(for: sourceC).isFailed)

        OrderedCatalogURLProtocol.configure(
            primaryURL: sourceA,
            primaryData: dataA,
            secondaryURL: sourceB,
            secondaryData: dataB,
            failingURL: sourceC
        )
        await manager.refreshAvailableUpdates()
        #expect(manager.latestRemoteItemsByPluginId["fixture.plugin"]?.platformName == "Primary Source Name")
        #expect(manager.health(for: sourceC).isFailed)
    }

    enum IndexRequestTermination: CaseIterable {
        case deadline
        case callerCancellation
    }

    @Test("An index deadline and caller cancellation stop the underlying request", arguments: IndexRequestTermination.allCases)
    @MainActor
    func indexRequestTermination(_ termination: IndexRequestTermination) async throws {
        let fixtureID = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(fixtureID)
        let url = try #require(URL(string: "https://stalled-source.example.invalid/\(fixtureID).json"))
        let defaults = try #require(UserDefaults(suiteName: fixtureID))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledIndexURLProtocol.self]
        let session = URLSession(configuration: configuration)
        StalledIndexURLProtocol.observe(url)
        defer {
            session.invalidateAndCancel()
            StalledIndexURLProtocol.removeObservation(for: url)
            defaults.removePersistentDomain(forName: fixtureID)
            try? FileManager.default.removeItem(at: root)
        }

        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let runtime = LiveParsePluginManager(storage: storage, session: session)
        let timeout: Duration = termination == .deadline ? .milliseconds(250) : .seconds(30)
        let timeoutGate = IndexTimeoutGate()
        let manager = PluginSourceManager(
            pluginManager: runtime,
            defaults: defaults,
            syncSourceChanges: false,
            indexFetchTimeout: timeout,
            indexFetchSleep: { try await timeoutGate.sleep(for: $0) }
        )
        let fetch = Task { await manager.fetchIndex(from: url.absoluteString) }
        defer { fetch.cancel() }

        let started = await StalledIndexURLProtocol.waitFor(.started, for: url)
        try #require(started, "URLSession must start the request before either cancellation route is checked")
        if termination == .deadline {
            #expect(manager.isFetchingIndex)
            #expect(!StalledIndexURLProtocol.didObserve(.stopped, for: url))
            await timeoutGate.waitUntilScheduled()
            #expect(await timeoutGate.durations == [timeout])
            await timeoutGate.release()
        } else {
            fetch.cancel()
        }

        let stopped = await StalledIndexURLProtocol.waitFor(.stopped, for: url)
        try #require(stopped, "The request must stop before session teardown")
        await fetch.value
        #expect(!manager.isFetchingIndex)
        #expect(manager.remotePlugins.isEmpty)
        if termination == .deadline {
            let message = try #require(manager.errorMessage)
            #expect(message.contains("超时"))
        } else {
            #expect(manager.errorMessage?.contains("超时") != true)
        }
    }

    #if os(macOS)
    @Test("Silent batch update upgrades non-interactive candidates once and refreshes loaded catalogs without extra index requests")
    @MainActor
    func silentBatchUpdateAndCachedRefresh() async throws {
        let root = temporaryDirectoryURL()
        let suite = UUID().uuidString
        defer {
            CountingFileCatalogURLProtocol.reset()
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingFileCatalogURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let indexURL = "https://source-a.example.invalid/catalog.json"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set([indexURL], forKey: "AngelLive.PluginSource.URLs")

        let storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("installed"))
        let runtime = LiveParsePluginManager(storage: storage, session: session)
        let updater = LiveParsePluginUpdater(storage: storage, session: session)
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)

        func makeArchive(
            id: String, version: String, domains: [String] = [], declaresLogin: Bool = false
        ) async throws -> LiveParseRemotePluginItem {
            let staging = root.appendingPathComponent(UUID().uuidString)
            let flow = domains.isEmpty
                ? nil
                : ManifestLoginFlow(loginURL: "https://login.example.invalid", cookieDomains: domains, authSignalCookies: [])
            let manifest = LiveParsePluginManifest(
                pluginId: id,
                version: version,
                apiVersion: 1,
                displayName: id,
                liveTypes: [id],
                entry: "plugin.js",
                loginFlow: flow
            )
            let zipFile = root.appendingPathComponent("\(id)-\(version).zip")
            let status = try await PluginArchiveFixture.write(manifest, in: staging, to: zipFile)
            try #require(status == 0)
            let zipData = try Data(contentsOf: zipFile)
            let remoteZipURL = "https://source-a.example.invalid/\(id)-\(version).zip"
            CountingFileCatalogURLProtocol.register(url: remoteZipURL, data: zipData)
            return LiveParseRemotePluginItem(
                pluginId: id,
                version: version,
                platformName: id,
                zipURL: remoteZipURL,
                sha256: updater.sha256Hex(zipData),
                requiresLogin: declaresLogin
            )
        }

        let initialA = try await makeArchive(id: "source-a", version: "1.0.0")
        let initialB = try await makeArchive(id: "source-b", version: "1.0.0", domains: ["login.example.invalid"])
        let initialAuthorized = try await makeArchive(id: "fixture.plugin.authorized", version: "1.0.0", domains: ["login.example.invalid"])
        let initialNewLogin = try await makeArchive(id: "fixture.plugin.new-login", version: "1.0.0")
        let initialTransfer = try await makeArchive(id: "fixture.plugin.transfer", version: "1.0.0")
        for item in [initialA, initialB, initialAuthorized, initialNewLogin] {
            _ = try await updater.installAndActivate(item: item, manager: runtime, sourceURL: indexURL)
        }
        _ = try await updater.installAndActivate(
            item: initialTransfer, manager: runtime, sourceURL: "https://source-b.example.invalid/catalog.json"
        )

        let updatedA = try await makeArchive(id: "source-a", version: "2.0.0")
        let updatedB = try await makeArchive(
            id: "source-b", version: "2.0.0", domains: ["login.example.invalid", "other.example.invalid"], declaresLogin: true
        )
        let updatedAuthorized = try await makeArchive(
            id: "fixture.plugin.authorized", version: "2.0.0", domains: ["login.example.invalid"], declaresLogin: true
        )
        let updatedNewLogin = try await makeArchive(
            id: "fixture.plugin.new-login", version: "2.0.0", domains: ["login.example.invalid"], declaresLogin: true
        )
        let updatedTransfer = try await makeArchive(id: "fixture.plugin.transfer", version: "2.0.0")
        let updates = [updatedA, updatedB, updatedAuthorized, updatedNewLogin, updatedTransfer]
        let indexData = try JSONEncoder().encode(
            LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: updates)
        )
        CountingFileCatalogURLProtocol.register(url: indexURL, data: indexData)

        let consent = CountingConsentRecorder()
        manager.consentRequester = consent

        await manager.fetchAllSourceIndexes()
        for item in updates {
            #expect(manager.hasUpdate(for: item.pluginId))
        }
        #expect(manager.canAttemptSilentUpdate(for: updatedA.pluginId))
        #expect(manager.canAttemptSilentUpdate(for: updatedB.pluginId))
        #expect(manager.canAttemptSilentUpdate(for: updatedAuthorized.pluginId))
        #expect(!manager.canAttemptSilentUpdate(for: updatedNewLogin.pluginId))
        #expect(!manager.canAttemptSilentUpdate(for: updatedTransfer.pluginId))
        let requestsBeforeBatch = CountingFileCatalogURLProtocol.requestCount(for: indexURL)
        #expect(requestsBeforeBatch == 1)

        let updatedCount = await manager.updateAllPlugins(
            pluginIds: updates.map(\.pluginId),
            allowInteractiveConsent: false
        )
        #expect(updatedCount == 2)
        #expect(manager.updateBatch.succeededPluginIds == [updatedA.pluginId, updatedAuthorized.pluginId])
        #expect(consent.count == 0)
        #expect(manager.installedVersion(for: "source-a") == "2.0.0")
        #expect(manager.installedVersion(for: "source-b") == "1.0.0")
        #expect(manager.installedVersion(for: updatedAuthorized.pluginId) == "2.0.0")
        #expect(manager.updateBatch.outcomes[updatedB.pluginId] == .cancelled)
        let expandedDomainURL = try #require(updatedB.zipURL)
        #expect(CountingFileCatalogURLProtocol.requestCount(for: expandedDomainURL) == 1)
        for item in [updatedNewLogin, updatedTransfer] {
            #expect(manager.installedVersion(for: item.pluginId) == "1.0.0")
            let url = try #require(item.zipURL)
            #expect(CountingFileCatalogURLProtocol.requestCount(for: url) == 0)
        }

        await manager.refreshCatalogFromLoadedSources()
        #expect(!manager.hasUpdate(for: "source-a"))
        #expect(manager.hasUpdate(for: "source-b"))
        #expect(CountingFileCatalogURLProtocol.requestCount(for: indexURL) == requestsBeforeBatch)
    }
    #endif
}

private actor IndexTimeoutGate {
    private var requestedDurations: [Duration] = []
    private var scheduledWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false
    private var sleepWaiter: CheckedContinuation<Void, Error>?

    var durations: [Duration] { requestedDurations }

    func waitUntilScheduled() async {
        guard requestedDurations.isEmpty else { return }
        await withCheckedContinuation { scheduledWaiters.append($0) }
    }

    func sleep(for duration: Duration) async throws {
        requestedDurations.append(duration)
        let pending = scheduledWaiters
        scheduledWaiters.removeAll()
        for waiter in pending { waiter.resume() }
        if released { return }
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if released {
                    continuation.resume()
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sleepWaiter = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelSleepWaiter() }
        }
    }

    func release() {
        released = true
        sleepWaiter?.resume()
        sleepWaiter = nil
    }

    private func cancelSleepWaiter() {
        sleepWaiter?.resume(throwing: CancellationError())
        sleepWaiter = nil
    }
}

private final class StalledIndexURLProtocol: URLProtocol {
    enum Event: Hashable, Sendable { case started, stopped }

    private struct WaiterKey: Hashable, Sendable {
        let url: URL
        let event: Event
    }

    private struct State {
        var events: [URL: Set<Event>] = [:]
        var waiters: [WaiterKey: [UUID: CheckedContinuation<Bool, Never>]] = [:]
    }

    // URLSession invokes the callbacks off the main actor. The lock owns both the event log
    // and deterministic waiters so tests never busy-poll @MainActor under heavy suite concurrency.
    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func observe(_ url: URL) {
        state.withLock { $0.events[url] = [] }
    }

    static func removeObservation(for url: URL) {
        let pending = state.withLock { current -> [CheckedContinuation<Bool, Never>] in
            current.events[url] = nil
            var continuations: [CheckedContinuation<Bool, Never>] = []
            for event in [Event.started, Event.stopped] {
                let key = WaiterKey(url: url, event: event)
                if let entries = current.waiters.removeValue(forKey: key) {
                    continuations.append(contentsOf: entries.values)
                }
            }
            return continuations
        }
        for continuation in pending {
            continuation.resume(returning: false)
        }
    }

    static func didObserve(_ event: Event, for url: URL) -> Bool {
        state.withLock { $0.events[url]?.contains(event) == true }
    }

    static func waitFor(_ event: Event, for url: URL, timeout: Duration = .seconds(30)) async -> Bool {
        if didObserve(event, for: url) { return true }
        let key = WaiterKey(url: url, event: event)
        let waiterID = UUID()
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout, clock: .continuous)
            let timedOut = state.withLock { current in
                current.waiters[key]?.removeValue(forKey: waiterID)
            }
            timedOut?.resume(returning: false)
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enum Registration { case alreadyObserved, cancelledBeforeRegister, registered }
                let registration = state.withLock { current -> Registration in
                    if current.events[url]?.contains(event) == true {
                        return .alreadyObserved
                    }
                    if Task.isCancelled {
                        return .cancelledBeforeRegister
                    }
                    current.waiters[key, default: [:]][waiterID] = continuation
                    return .registered
                }
                switch registration {
                case .alreadyObserved:
                    continuation.resume(returning: true)
                case .cancelledBeforeRegister:
                    continuation.resume(returning: false)
                case .registered:
                    break
                }
            }
        } onCancel: {
            let cancelled = state.withLock { current in
                current.waiters[key]?.removeValue(forKey: waiterID)
            }
            cancelled?.resume(returning: false)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "stalled-source.example.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() { record(.started) }
    override func stopLoading() { record(.stopped) }

    private func record(_ event: Event) {
        guard let url = request.url else { return }
        let key = WaiterKey(url: url, event: event)
        let waiters = Self.state.withLock { current -> [CheckedContinuation<Bool, Never>] in
            current.events[url]?.insert(event)
            guard let entries = current.waiters.removeValue(forKey: key) else { return [] }
            return Array(entries.values)
        }
        for continuation in waiters {
            continuation.resume(returning: true)
        }
    }
}

@MainActor
private final class CountingConsentRecorder: PluginInstallConsentRequesting {
    private(set) var count = 0
    func requestConsent(reason: PluginInstallConsentReason) async -> Bool {
        count += 1
        return true
    }
}

private final class OrderedCatalogURLProtocol: URLProtocol {
    private struct State: Sendable {
        var primaryURL = ""
        var primaryData = Data()
        var secondaryURL = ""
        var secondaryData = Data()
        var failingURL = ""
        var secondaryDelivered = false
        var waitingPrimary: FixtureHTTPResponse?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private let delivery = FixtureHTTPResponse.Delivery()

    static func configure(
        primaryURL: String,
        primaryData: Data,
        secondaryURL: String,
        secondaryData: Data,
        failingURL: String
    ) {
        state.withLock {
            $0 = State(
                primaryURL: primaryURL,
                primaryData: primaryData,
                secondaryURL: secondaryURL,
                secondaryData: secondaryData,
                failingURL: failingURL
            )
        }
    }

    static func reset() {
        state.withLock { $0 = State() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? ""
        let snapshot = Self.state.withLock { $0 }
        if urlString == snapshot.failingURL {
            let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            delivery.perform { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
            delivery.perform { client?.urlProtocolDidFinishLoading(self) }
            return
        }
        if urlString == snapshot.secondaryURL {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            if let client {
                FixtureHTTPResponse(
                    protocolInstance: self, client: client, response: response, data: snapshot.secondaryData, delivery: delivery
                ).deliver()
            }
            let primary = Self.state.withLock { current -> FixtureHTTPResponse? in
                current.secondaryDelivered = true
                let pending = current.waitingPrimary
                current.waitingPrimary = nil
                return pending
            }
            primary?.deliver()
            return
        }
        if urlString == snapshot.primaryURL {
            guard let url = request.url, let client else { return }
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let pending = FixtureHTTPResponse(
                protocolInstance: self, client: client, response: response, data: snapshot.primaryData, delivery: delivery
            )
            let deliverImmediately = Self.state.withLock { current -> Bool in
                if current.secondaryDelivered { return true }
                current.waitingPrimary = pending
                return false
            }
            if deliverImmediately { pending.deliver() }
            return
        }
        delivery.perform { client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist)) }
    }

    override func stopLoading() {
        Self.state.withLock { [delivery] state in
            if state.waitingPrimary?.delivery === delivery { state.waitingPrimary = nil }
        }
        delivery.stop()
    }
}

private final class CountingFileCatalogURLProtocol: URLProtocol {
    private struct State: Sendable {
        var payloads: [String: Data] = [:]
        var counts: [String: Int] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func register(url: String, data: Data) {
        state.withLock { $0.payloads[url] = data }
    }

    static func requestCount(for url: String) -> Int {
        state.withLock { $0.counts[url, default: 0] }
    }

    static func reset() {
        state.withLock { $0 = State() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? ""
        let payload = Self.state.withLock { current -> Data? in
            current.counts[urlString, default: 0] += 1
            return current.payloads[urlString]
        }
        guard let payload, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let contentType = urlString.hasSuffix(".json") ? "application/json" : "application/zip"
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": contentType, "Content-Length": "\(payload.count)"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
