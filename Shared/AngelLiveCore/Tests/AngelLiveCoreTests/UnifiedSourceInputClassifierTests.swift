import Foundation
import os.lock
import Testing
@testable import AngelLiveCore

private struct InputPluginResolver: UnifiedPluginSourceResolving {
    let key: String
    let sources: [String]

    func isKey(_ input: String) async -> Bool { input == key }
    func addSourceFromInput(_ input: String, requireValidIndex: Bool) async -> [String] { sources }
}

private struct InputMIMEFetcher: PlaylistFetching {
    let mimeType: String
    var body = Data()
    func fetch(url: URL, userAgent: String?, headers: [String: String], limit: Int,
               allowTruncation: Bool, timeout: TimeInterval) async throws -> PlaylistFetchResult {
        PlaylistFetchResult(data: body, finalURL: url, truncated: allowTruncation, mimeType: mimeType)
    }
}

private final class StreamingInputURLProtocol: URLProtocol {
    private struct State {
        var stopped = false
        var waiter: AsyncStream<Void>.Continuation?
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let kind = url.lastPathComponent
        guard
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": kind == "live" ? "video/x-flv" : "application/x-fixture"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let bytes: Data = switch kind {
        case "bounded": Data(repeating: 0x61, count: 65_537)
        case "index": Data("\u{feff} \n{\"apiVersion\":".utf8)
        default: Data([0x46, 0x4c, 0x56, 0x01, 0x05])
        }
        client?.urlProtocol(self, didLoad: bytes)
        // Deliberately never finish the response: the probe must stop the task itself.
    }

    override func stopLoading() {
        let waiter = Self.state.withLock { state -> AsyncStream<Void>.Continuation? in
            state.stopped = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.yield(())
        waiter?.finish()
    }

    static func reset() { state.withLock { $0 = State() } }

    static func waitUntilStopped() async -> Bool {
        let stream = AsyncStream<Void> { continuation in
            let alreadyStopped = state.withLock { state -> Bool in
                if state.stopped { return true }
                state.waiter = continuation
                return false
            }
            if alreadyStopped {
                continuation.yield(())
                continuation.finish()
            }
        }
        for await _ in stream { return true }
        return false
    }
}

@Suite("Unified source input classifier")
struct UnifiedSourceInputClassifierTests {
    private static let url = "https://stream.example.invalid/live"
    private static let source = "https://plugins.example.invalid/index.json"

    private func classifier(_ fetcher: any PlaylistFetching, sources: [String] = []) -> UnifiedSourceInputClassifier {
        let store = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        let service = PlaylistPlatformService(store: store, fetcher: fetcher, cacheDirectory: nil)
        return UnifiedSourceInputClassifier(
            fetcher: fetcher,
            pluginResolver: InputPluginResolver(key: "fixture-key", sources: sources),
            playlistService: service
        )
    }

    @Test("known stream protocols and file extensions need no probe", arguments: [
        "rtmp://stream.example.invalid/live", "rtmps://stream.example.invalid/live",
        "rtsp://stream.example.invalid/live", "rtsps://stream.example.invalid/live",
        "mms://stream.example.invalid/live", "srt://stream.example.invalid/live",
        "https://stream.example.invalid/video.mp4", "https://stream.example.invalid/video.flv",
        "https://stream.example.invalid/video.mkv", "https://stream.example.invalid/live.ts",
        "https://stream.example.invalid/audio.AAC?key=fixture"
    ])
    func immediateStream(_ url: String) async {
        let fetcher = PlaylistFakeFetcher()
        guard case .directStream(let actual, _) = await classifier(fetcher).resolve(url) else {
            Issue.record("Expected a direct stream")
            return
        }
        #expect(actual == url)
        #expect(fetcher.requestCount(url) == 0)
    }

    @Test("HLS master and media manifests are direct streams", arguments: [
        "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nvariant.m3u8\n",
        "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\nsegment.ts\n"
    ])
    func hls(_ body: String) async {
        let fetcher = PlaylistFakeFetcher()
        for address in [Self.url, Self.url + ".m3u8"] {
            fetcher.set(address, body)
            guard case .directStream(let url, _) = await classifier(fetcher).resolve(address) else {
                Issue.record("Expected a direct stream")
                return
            }
            #expect(url == address)
        }
    }

    @Test("channel playlists obtain a complete preview")
    func channelPreview() async {
        let fetcher = PlaylistFakeFetcher()
        fetcher.set(Self.url, "#EXTM3U\n#EXTINF:-1 group-title=\"A\",First\nhttps://stream.example.invalid/a\n#EXTINF:-1 group-title=\"B\",Second\nhttps://stream.example.invalid/b\n")
        guard case .playlist(let url, let preview) = await classifier(fetcher).resolve(Self.url) else {
            Issue.record("Expected a playlist preview")
            return
        }
        #expect(url == Self.url)
        #expect(preview.channelCount == 2)
        #expect(preview.groupCount == 2)
    }

    @Test("binary stream signatures are accepted", arguments: [
        Data([0x46, 0x4c, 0x56, 0x01, 0x05]), Data([0x1a, 0x45, 0xdf, 0xa3]),
        Data([0, 0, 0, 20] + "ftyp".utf8)
    ])
    func binaryStream(_ data: Data) async {
        let fetcher = PlaylistFakeFetcher()
        fetcher.setBytes(Self.url, data)
        guard case .directStream = await classifier(fetcher).resolve(Self.url) else {
            Issue.record("Expected a direct stream")
            return
        }
    }

    @Test("transport stream packet signatures identify an extensionless stream")
    func transportStream() async {
        let fetcher = PlaylistFakeFetcher()
        var bytes = Data(repeating: 0, count: 189)
        bytes[0] = 0x47
        bytes[188] = 0x47
        fetcher.setBytes(Self.url, bytes)
        guard case .directStream = await classifier(fetcher).resolve(Self.url) else {
            Issue.record("Expected a transport stream")
            return
        }
    }

    @Test("media MIME types identify streams without waiting for a body", arguments: [
        "video/mp4", "video/x-flv", "application/octet-stream", "audio/aac"
    ])
    func mediaMIME(_ type: String) async {
        guard case .directStream(let url, _) = await classifier(InputMIMEFetcher(mimeType: type)).resolve(Self.url) else {
            Issue.record("Expected a direct stream")
            return
        }
        #expect(url == Self.url)
    }

    @Test("explicit playlist mode reads an octet-stream channel list")
    func explicitOctetPlaylist() async {
        let body = Data("#EXTM3U\n#EXTINF:-1,Channel\nhttps://stream.example.invalid/a\n".utf8)
        let fetcher = InputMIMEFetcher(mimeType: "application/octet-stream", body: body)
        guard case .playlist(_, let preview) = await classifier(fetcher).resolve(Self.url, mode: .playlist) else {
            Issue.record("Expected a playlist preview")
            return
        }
        #expect(preview.channelCount == 1)
    }

    @Test("an empty channel list reports the preview error")
    func noChannels() async {
        let fetcher = PlaylistFakeFetcher()
        fetcher.set(Self.url, "#EXTM3U\n#PLAYLIST:Empty\n")
        let message = PlaylistPlatformService.userMessage(for: M3UPlaylistError.noChannels)
        #expect(await classifier(fetcher).resolve(Self.url) == .failure(message: message))
    }

    @Test("an extensionless JSON plugin index is recognized by content")
    func jsonIndex() async {
        let fetcher = PlaylistFakeFetcher()
        fetcher.set(Self.url, #"{"apiVersion":1,"plugins":[]}"#)
        guard case .pluginSources(let urls) = await classifier(fetcher, sources: [Self.url]).resolve(Self.url) else {
            Issue.record("Expected a plugin source")
            return
        }
        #expect(urls == [Self.url])
        let json = InputMIMEFetcher(mimeType: "application/json; charset=utf-8")
        #expect(await classifier(json, sources: [Self.url]).resolve(Self.url) == .pluginSources(urls: [Self.url]))
    }

    @Test("direct mode requires a supported scheme and a host", arguments: [
        "file:///tmp/video.mp4", "ftp://stream.example.invalid/video.mp4", "rtsp:///player", "garbage"
    ])
    func invalidDirectStream(_ input: String) async {
        guard case .failure = await classifier(PlaylistFakeFetcher()).resolve(input, mode: .directStream) else {
            Issue.record("Expected invalid stream input")
            return
        }
    }

    @Test("explicit direct stream mode does not probe and title excludes query")
    func explicitDirectStream() async {
        let url = Self.url + "?token=fixture-secret"
        let fetcher = PlaylistFakeFetcher()
        guard case .directStream(let actual, let title) = await classifier(fetcher).resolve(url, mode: .directStream) else {
            Issue.record("Expected a direct stream")
            return
        }
        #expect(actual == url)
        #expect(!title.contains("fixture-secret"))
        #expect(!title.contains("?"))
        #expect(fetcher.requestCount(url) == 0)
    }

    @Test("share key results preserve success and failure")
    func shareKey() async {
        let fetcher = PlaylistFakeFetcher()
        guard case .pluginSources(let urls) = await classifier(fetcher, sources: [Self.source]).resolve("fixture-key") else {
            Issue.record("Expected plugin sources")
            return
        }
        #expect(urls == [Self.source])
        guard case .failure = await classifier(fetcher).resolve("fixture-key") else {
            Issue.record("Expected a failed share key")
            return
        }
    }

    @Test("invalid input and HTML return a failure", arguments: ["", "not a URL", "https://stream.example.invalid/live"])
    func invalidInput(_ input: String) async {
        let fetcher = PlaylistFakeFetcher()
        fetcher.set(Self.url, "<html><body>fixture</body></html>")
        guard case .failure = await classifier(fetcher).resolve(input) else {
            Issue.record("Expected invalid input to fail")
            return
        }
    }

    @Test("a JSON source remains a plugin source without a successful probe")
    func jsonExtension() async {
        let fetcher = PlaylistFakeFetcher()
        guard case .pluginSources(let urls) = await classifier(fetcher, sources: [Self.source]).resolve(Self.source) else {
            Issue.record("Expected a plugin source")
            return
        }
        #expect(urls == [Self.source])
    }

    @Test("explicit source modes preserve the chosen interpretation")
    func explicitModes() async {
        let fetcher = PlaylistFakeFetcher()
        fetcher.set(Self.url, "#EXTM3U\n#EXTINF:-1,Channel\nhttps://stream.example.invalid/a\n")
        guard case .playlist(let url, let preview) = await classifier(fetcher).resolve(Self.url, mode: .playlist) else {
            Issue.record("Expected an explicit playlist preview")
            return
        }
        #expect(url == Self.url)
        #expect(preview.channelCount == 1)
        guard case .pluginSources(let urls) = await classifier(fetcher, sources: [Self.url]).resolve(Self.url, mode: .pluginSource) else {
            Issue.record("Expected an explicit plugin source")
            return
        }
        #expect(urls == [Self.url])
    }

    @Test("failed m3u preview is an error while failed m3u8 may be a stream")
    func playlistProbeFailure() async {
        let fetcher = PlaylistFakeFetcher()
        let playlist = "https://playlist.example.invalid/list.m3u"
        let stream = "https://playlist.example.invalid/live.m3u8"
        guard case .failure = await classifier(fetcher).resolve(playlist) else {
            Issue.record("Expected the unavailable channel playlist to fail")
            return
        }
        guard case .directStream(let url, _) = await classifier(fetcher).resolve(stream) else {
            Issue.record("Expected the unavailable HLS address to remain playable")
            return
        }
        #expect(url == stream)
    }

    @Test("never-ending media probes stop promptly and respect the byte limit", .timeLimit(.minutes(1)))
    func cancelsInfiniteVideo() async throws {
        StreamingInputURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingInputURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let fetcher = URLSessionPlaylistFetcher(session: session, forSourceInput: true)
        let result = try await fetcher.fetch(url: URL(string: Self.url)!, userAgent: nil, headers: [:],
                                             limit: 64 * 1024, allowTruncation: true, timeout: 8)
        #expect(result.data.isEmpty)
        #expect(result.mimeType == "video/x-flv")
        #expect(await StreamingInputURLProtocol.waitUntilStopped())

        StreamingInputURLProtocol.reset()
        let magicURL = URL(string: "https://stream.example.invalid/magic")!
        let magic = try await fetcher.fetch(url: magicURL, userAgent: nil, headers: [:],
                                            limit: 64 * 1024, allowTruncation: true, timeout: 8)
        #expect(magic.data.starts(with: [0x46, 0x4c, 0x56]))
        #expect(magic.data.count == 3)
        #expect(await StreamingInputURLProtocol.waitUntilStopped())

        StreamingInputURLProtocol.reset()
        let indexURL = URL(string: "https://plugins.example.invalid/index")!
        let prefix = try await fetcher.fetch(url: indexURL, userAgent: nil, headers: [:],
                                             limit: 64 * 1024, allowTruncation: true, timeout: 8)
        #expect(prefix.data == Data("\u{feff} \n{".utf8))
        #expect(await StreamingInputURLProtocol.waitUntilStopped())

        StreamingInputURLProtocol.reset()
        let boundedURL = URL(string: "https://stream.example.invalid/bounded")!
        let bounded = try await fetcher.fetch(url: boundedURL, userAgent: nil, headers: [:],
                                              limit: 64 * 1024, allowTruncation: true, timeout: 8)
        #expect(bounded.data.count == 64 * 1024)
        #expect(bounded.truncated)
        #expect(await StreamingInputURLProtocol.waitUntilStopped())
    }
}
