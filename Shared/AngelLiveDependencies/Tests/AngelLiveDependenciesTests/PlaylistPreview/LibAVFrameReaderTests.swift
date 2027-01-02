import AngelLiveCore
import Foundation
import NIO
import NIOHTTP1
import Testing
@testable import AngelLiveDependencies

private struct Response: Sendable {
    var data = Data()
    var status = HTTPResponseStatus.ok
    var redirect: String?
    var requiredHeader: String?
    var noHeaders = false
    var stall = false
    var size: Int?
    var chunked = false
    var signal: AsyncStream<Void>.Continuation?
}

private final class PreviewHTTPHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    let responses: [String: Response]
    init(_ responses: [String: Response]) { self.responses = responses }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .head(let request) = unwrapInboundIn(data) else { return }
        let reply = responses[request.uri] ?? .init(status: .notFound)
        var headers = NIOHTTP1.HTTPHeaders()
        var status = reply.status
        if let header = reply.requiredHeader, request.headers.first(name: "x-role") != header { status = .forbidden }
        if reply.noHeaders && ["x-role", "authorization", "cookie", "origin", "referer"].contains(where: {
            request.headers.contains(name: $0)
        }) { status = .forbidden }
        if let redirect = reply.redirect { headers.add(name: "Location", value: redirect) }
        if status == .tooManyRequests { headers.add(name: "Retry-After", value: "1234") }
        if reply.chunked { headers.add(name: "Transfer-Encoding", value: "chunked") }
        else { headers.add(name: "Content-Length", value: String(reply.size ?? reply.data.count)) }
        context.write(wrapOutboundOut(.head(.init(version: .http1_1, status: status, headers: headers))), promise: nil)
        if !reply.data.isEmpty {
            var buffer = context.channel.allocator.buffer(capacity: reply.data.count)
            buffer.writeBytes(reply.data)
            context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        }
        reply.signal?.yield()
        if !reply.stall { context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil) }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)))
struct LibAVFrameReaderTests {
    private func withServer(_ responses: [String: Response], perform: (URL) async throws -> Void) async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let server = try await ServerBootstrap(group: group).childChannelInitializer { channel in
            channel.pipeline.configureHTTPServerPipeline().flatMap {
                channel.pipeline.addHandler(PreviewHTTPHandler(responses))
            }
        }.bind(host: "127.0.0.1", port: 0).get()
        do {
            let port = try #require(server.localAddress?.port)
            let origin = try #require(URL(string: "http://127.0.0.1:\(port)"))
            try await perform(origin)
            try await server.close().get()
            try await group.shutdownGracefully()
        } catch {
            try? await server.close().get()
            try? await group.shutdownGracefully()
            throw error
        }
    }

    private func read(_ url: URL, origins: Set<URL> = [], allow: Bool = true,
                      release: PreviewReleaseObserver? = nil) async throws -> PreviewFrameResult {
        let id = PreviewIdentity(key: ChannelKey(scope: "test", instanceID: UUID(), roomID: "channel"),
                                 sourceRevision: "source", contentRevision: "line")
        let line = try #require(PlaylistPreviewInput(identity: id, url: url, manifestHeaders: ["X-Role": "manifest"],
            streamHeaders: ["X-Role": "stream", "Authorization": "fixture", "Cookie": "discard"]))
        let reader = allow ? LibAVFrameReader(testLoopbackOrigins: origins, release: release) : LibAVFrameReader()
        return await reader.frame(for: line, limits: .init())
    }

    @Test func realTSFLVAndHLS() async throws {
        let fixture = try PreviewVideoFixture()
        let master = Data("""
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=50000,CODECS="mp4a.40.2"
        unused-audio
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        unused-high
        #EXT-X-STREAM-INF:BANDWIDTH=100000,RESOLUTION=320x180,CODECS="mp4v.20.9"
        media.m3u8
        """.utf8)
        let media = Data("""
        #EXTM3U
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXTINF:1,
        unused-old
        #EXTINF:1,
        video.ts
        #EXT-X-PART:DURATION=0.2,URI="unused-part"
        """.utf8)
        try await withServer([
            "/video.ts": .init(data: fixture.video, requiredHeader: "stream"),
            "/video.flv": .init(data: fixture.flv, requiredHeader: "stream"),
            "/master.m3u8": .init(data: master, requiredHeader: "manifest"),
            "/media.m3u8": .init(data: media, requiredHeader: "manifest")
        ]) { base in
            for (path, count) in [("video.ts", fixture.video.count), ("video.flv", fixture.flv.count),
                                  ("master.m3u8", master.count + media.count + fixture.video.count)] {
                let result = try await read(base.appendingPathComponent(path))
                print("PREVIEW_FRAME", path, result.received)
                let image = try result.outcome.get()
                #expect(image.pixelWidth == 320 && image.pixelHeight == 180)
                #expect(image.jpeg.starts(with: [0xff, 0xd8]))
                #expect(result.received == count)
            }
        }
    }

    @Test func fragmentedMediaRequiresInitializationAndIndependentFrame() async throws {
        let data = try PreviewVideoFixture(fragmented: true).video
        let index = try #require(data.range(of: Data("moof".utf8))).lowerBound - 4
        let manifest = Data("#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:1,\nlast.m4s".utf8)
        try await withServer([
            "/init.mp4": .init(data: data.prefix(index), requiredHeader: "stream"),
            "/last.m4s": .init(data: data.subdata(in: index..<data.count), requiredHeader: "stream"),
            "/list.m3u8": .init(data: manifest, requiredHeader: "manifest")
        ]) { base in
            let result = try await read(base.appendingPathComponent("list.m3u8"))
            print("PREVIEW_FRAME fmp4", result.received)
            #expect(try result.outcome.get().pixelWidth == 320)
            #expect(result.received == data.count + manifest.count)
        }
    }

    @Test func crossOriginStripsHeadersAndRejectsUnauthorizedRoutes() async throws {
        let body = try PreviewVideoFixture().video
        try await withServer(["/video": .init(data: body, noHeaders: true)]) { other in
            try await withServer([
                "/go.ts": .init(status: .found, redirect: other.appendingPathComponent("video").absoluteString,
                             requiredHeader: "stream"),
                "/opaque": .init(data: body, noHeaders: true),
                "/loop": .init(status: .found, redirect: "/loop"),
                "/limited": .init(status: .tooManyRequests),
                "/local": .init(status: .found, redirect: "file:///fixture")
            ]) { (base: URL) async throws -> Void in
                let go = base.appendingPathComponent("go.ts")
                #expect(try await read(base.appendingPathComponent("opaque")).outcome.get().pixelWidth == 320)
                #expect(try await read(go, origins: [other]).outcome.get().pixelWidth == 320)
                #expect(try await read(go).outcome == .failure(.accessDenied))
                #expect(try await read(go, allow: false).outcome == .failure(.accessDenied))
                #expect(try await read(base.appendingPathComponent("loop")).outcome == .failure(.accessDenied))
                let local = try await read(base.appendingPathComponent("local"))
                #expect(local.outcome == .failure(.accessDenied))
                #expect(try await read(base.appendingPathComponent("limited")).outcome == .failure(.http(429, retryAfter: 1234)))
            }
        }
    }

    @Test func rejectsOversizedProtectedPartialAndOverBudgetResponses() async throws {
        let media = Data("#EXTM3U\n#EXT-X-MAP:URI=\"init\"\n#EXTINF:1,\nvideo.m4s".utf8)
        let encrypted = Data("#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:1,\nvideo.ts".utf8)
        let partial = Data("#EXTM3U\n#EXT-X-PART:DURATION=0.1,URI=\"part\"".utf8)
        try await withServer([
            "/large": .init(data: Data(count: (4 << 20) + 1)),
            "/large.m3u8": .init(data: Data(count: (256 << 10) + 1)),
            "/media.m3u8": .init(data: media),
            "/init": .init(data: Data(count: 4 << 20), chunked: true),
            "/encrypted.m3u8": .init(data: encrypted),
            "/partial.m3u8": .init(data: partial)
        ]) { base in
            for path in ["large", "large.m3u8"] {
                let result = try await read(base.appendingPathComponent(path))
                #expect(result.outcome == .failure(.budget))
                #expect(result.received == 0)
            }
            for path in ["encrypted.m3u8", "partial.m3u8"] {
                #expect(try await read(base.appendingPathComponent(path)).outcome == .failure(.unsupported))
            }
            let oversized = try await read(base.appendingPathComponent("media.m3u8"))
            #expect(oversized.outcome == .failure(.budget))
            #expect(oversized.received == 4 << 20)
        }
    }

    @Test func releasesEveryHandleBeforeReturning() async throws {
        let fixture = try PreviewVideoFixture()
        let (releases, sink) = AsyncStream<(PreviewResource, Bool)>.makeStream()
        let rounds = 20
        try await withServer(["/video.ts": .init(data: fixture.video)]) { base in
            for _ in 0..<rounds {
                _ = try await read(base.appendingPathComponent("video.ts")) {
                    sink.yield(($0, $1))
                }.outcome.get()
            }
            sink.finish()
        }
        var counts: [PreviewResource: Int] = [:]
        for await (resource, released) in releases {
            #expect(released)
            counts[resource, default: 0] += 1
        }
        for resource in PreviewResource.allCases { #expect(counts[resource] == rounds) }
        print("PREVIEW_RELEASE", rounds, counts.values.reduce(0, +))
    }

    @Test func deadlineAndCancellationWakeBlockedAVIO() async throws {
        let (events, signal) = AsyncStream<Void>.makeStream()
        let data = try PreviewVideoFixture().video.prefix(188)
        try await withServer(["/stall": .init(data: data, stall: true, size: 64000, signal: signal)]) { base in
            let url = base.appendingPathComponent("stall")
            var iterator = events.makeAsyncIterator()
            let start = ContinuousClock.now
            let result = try await read(url)
            let duration = start.duration(to: .now)
            print("PREVIEW_TIMEOUT", duration)
            #expect(result.outcome == .failure(.timeout))
            #expect(duration > .seconds(3.8) && duration < .seconds(4.5))
            _ = await iterator.next()
            let job = Task { try await read(url) }
            _ = await iterator.next()
            let cancel = ContinuousClock.now
            job.cancel()
            let cancelled = try await job.value
            #expect(cancelled.outcome == .failure(.cancelled))
            #expect(cancel.duration(to: .now) < .seconds(1))
            print("PREVIEW_CANCEL", cancel.duration(to: .now))
        }
    }
}
