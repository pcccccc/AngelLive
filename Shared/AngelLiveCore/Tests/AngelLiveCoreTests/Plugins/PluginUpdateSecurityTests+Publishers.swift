#if os(macOS)
import Foundation
import os
import Testing
@testable import AngelLiveCore

extension PluginUpdateSecurityTests {
    @Test("Bound source wins until removed and source transfer requires approval")
    func sourceBinding() async throws {
        let f = try SecurityCatalog()
        defer { f.cleanUp() }
        let initial = try await f.archive(version: "1.0.0", domains: ["login.example.invalid"])
        try f.publish([initial], at: f.source)
        await f.manager.fetchAllSourceIndexes()
        let recorder = SecurityConsent()
        recorder.allow = true
        f.manager.consentRequester = recorder
        #expect(await f.manager.installPlugins(pluginIds: ["fixture.plugin"], sourceURLs: [f.source.absoluteString]) == 1)
        #expect(f.storage.loadState().plugins["fixture.plugin"]?.sourceURL == f.source.absoluteString)
        #expect(recorder.count == 1)
        let own = try await f.archive(version: "2.0.0", domains: ["login.example.invalid"])
        let other = try await f.archive(version: "3.0.0", domains: ["login.example.invalid"])
        try f.publish([own], at: f.source)
        try f.publish([other], at: f.otherSource)
        await f.manager.fetchAllSourceIndexes(force: true)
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
        let update = try await f.archive(version: "2.0.0")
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
        let update = try await fixture.archive(version: "2.0.0")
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
        let root = temporaryDirectoryURL()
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

        func makeArchive(version: String) async throws -> (item: LiveParseRemotePluginItem, zipData: Data) {
            let dir = root.appendingPathComponent(UUID().uuidString)
            let flow = ManifestLoginFlow(loginURL: "https://login.example.invalid", cookieDomains: ["login.example.invalid"], authSignalCookies: [])
            let manifest = LiveParsePluginManifest(
                pluginId: "fixture.plugin", version: version, apiVersion: 1,
                liveTypes: ["fixture"], entry: "plugin.js", loginFlow: flow
            )
            let zipFile = root.appendingPathComponent("\(UUID().uuidString).zip")
            let status = try await PluginArchiveFixture.write(
                manifest, script: "var LiveParsePlugin = { apiVersion: 1, v: '\(version)' };",
                in: dir, to: zipFile
            )
            try #require(status == 0)
            let zipData = try Data(contentsOf: zipFile)
            let remoteURL = "https://source-a.example.invalid/packages/\(version).zip"
            let item = LiveParseRemotePluginItem(
                pluginId: "fixture.plugin", version: version,
                zipURL: remoteURL, sha256: updater.sha256Hex(zipData), requiresLogin: true
            )
            return (item, zipData)
        }

        let release206 = try await makeArchive(version: "2.0.6")
        let test207 = try await makeArchive(version: "2.0.7")
        let competitor300 = try await makeArchive(version: "3.0.0")
        let release208 = try await makeArchive(version: "2.0.8")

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
        await manager.fetchAllSourceIndexes(force: true)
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
#endif
