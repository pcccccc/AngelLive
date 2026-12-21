import Foundation
import Testing
@testable import AngelLiveCore

private final class SourceInputProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body: String
        switch url.lastPathComponent {
        case "offline.json":
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        case "master.m3u8": body = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\nhigh.m3u8"
        case "media.m3u8": body = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nsegment.ts"
        case "channels.m3u": body = "#EXTM3U\n#EXTINF:-1,A\nhttps://stream.example.invalid/a"
        case "unrelated": body = #"{"message":"fixture"}"#
        case "large": body = #"{"apiVersion":1,"plugins":["# + String(repeating: " ", count: 70_000) + "]}"
        default: body = #"{"apiVersion":1,"plugins":[]}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Unified subscription input and plugin index diagnostics")
struct UnifiedPluginSourceIntegrationTests {
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SourceInputProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("Updater flags channel lists only and strips the supplied URL", arguments: [
        "master.m3u8", "media.m3u8", "channels.m3u"
    ])
    func diagnostics(path: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let session = makeSession()
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: root)
        }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let updater = LiveParsePluginUpdater(storage: storage, session: session)
        let url = try #require(URL(string: "https://playlist.example.invalid/\(path)?token=fixture-secret"))
        do {
            _ = try await updater.fetchIndex(url: url)
            Issue.record("Expected a non-JSON response")
        } catch LiveParsePluginIndexFetchError.nonJSONResponse(let diagnostic) {
            #expect(diagnostic.isPlaylist == (path == "channels.m3u"))
            #expect(diagnostic.url.query == nil)
            #expect(!diagnostic.logDescription.contains("fixture-secret"))
            #expect(diagnostic.bodyPreview.isEmpty)
        }
    }

    @Test("A real manager retains unreachable JSON sources for retry and leaves installations untouched")
    @MainActor
    func optimisticSave() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        let session = makeSession()
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let runtime = LiveParsePluginManager(storage: storage, session: session)
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)
        let classifier = UnifiedSourceInputClassifier(pluginSourceManager: manager)
        let healthy = "https://plugins.example.invalid/index.json"
        let offline = "https://plugins.example.invalid/offline.json"
        #expect(await classifier.resolve(healthy) == .pluginSources(urls: [healthy]))
        #expect(manager.health(for: healthy) == .healthy(pluginCount: 0))
        #expect(await classifier.resolve(offline) == .pluginSources(urls: [offline]))
        guard case .failed = manager.health(for: offline) else {
            Issue.record("Unreachable subscription must be marked for retry")
            return
        }
        let inferred = UnifiedSourceInputClassifier(
            fetcher: URLSessionPlaylistFetcher(session: session, forSourceInput: true),
            pluginResolver: ManagedPluginSourceResolver(manager: manager)
        )
        let large = "https://plugins.example.invalid/large"
        #expect(await inferred.resolve(large) == .pluginSources(urls: [large]))
        #expect(manager.health(for: large) == .healthy(pluginCount: 0))
        guard case .failure = await inferred.resolve("https://plugins.example.invalid/unrelated") else {
            Issue.record("Unrelated JSON must fail validation")
            return
        }
        let reloaded = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)
        #expect(reloaded.sourceURLs == [healthy, offline, large])
        #expect(SandboxPluginCatalog.installedPluginMap(storage: storage).isEmpty)
    }
}
