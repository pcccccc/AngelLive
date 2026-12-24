import AngelLiveCore
import AngelLiveDependencies
import CommonCrypto
import CoreGraphics
import Foundation
import ImageIO
import Kingfisher
import os.lock
import Testing
import UniformTypeIdentifiers

@Suite("Kingfisher plugin image loading downloader pipeline")
struct PluginImageLoadingTests {

    // MARK: - Synthetic Image & Crypto Helpers

    private static func makePNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func aes128CBCEncryptNoPadding(_ plaintext: Data, key: Data, iv: Data) throws -> Data {
        let remainder = plaintext.count % kCCBlockSizeAES128
        let aligned = remainder == 0 ? plaintext.count : plaintext.count + (kCCBlockSizeAES128 - remainder)
        var padded = plaintext
        if aligned > plaintext.count {
            padded.append(contentsOf: repeatElement(UInt8(0), count: aligned - plaintext.count))
        }
        var output = Data(count: aligned)
        var moved = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
            padded.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            0,
                            keyBuf.baseAddress,
                            key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress,
                            aligned,
                            outBuf.baseAddress,
                            aligned,
                            &moved
                        )
                    }
                }
            }
        }
        try #require(status == kCCSuccess && moved == aligned)
        return output.prefix(plaintext.count)
    }

    private static func xorPrefix(_ input: Data, key: Data, prefixLength: Int) -> Data {
        let keyBytes = Array(key)
        var bytes = Array(input)
        let limit = min(prefixLength, bytes.count)
        for index in 0..<limit {
            bytes[index] ^= keyBytes[index % keyBytes.count]
        }
        return Data(bytes)
    }

    private static func pixelSize(of image: KFCrossPlatformImage) -> CGSize {
        #if os(macOS)
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return CGSize(width: cg.width, height: cg.height)
        }
        return image.size
        #else
        if let cg = image.cgImage {
            return CGSize(width: cg.width, height: cg.height)
        }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        #endif
    }

    private static func makePolicy() throws -> ResolvedPluginImageLoadingPolicy {
        try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(
                hosts: ["img.example.invalid"],
                headers: ["X-Source-Auth": "alpha", "Referer": "https://portal.example.invalid/"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .aes128CBC,
                    keyEncoding: .utf8,
                    key: "0123456789abcdef",
                    iv: "fedcba9876543210",
                    padding: .none
                )
            ),
            ManifestImageLoadingRule(
                hosts: ["alt.example.invalid"],
                headers: ["X-Alt-Ref": "beta"],
                decrypt: ManifestImageDecrypt(
                    algorithm: .xorPrefix,
                    keyEncoding: .utf8,
                    key: "fixture-xor-key",
                    prefixLength: 64
                )
            )
        ])))
    }

    private static func makePool(sessionID: String, maxPayloadBytes: Int = PluginImageDataTransformer.maxPayloadBytes) -> PluginImageDownloaderPool {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DependenciesMockImageURLProtocol.self]
        config.httpAdditionalHeaders = ["X-KF-Test-Session": sessionID]
        return PluginImageDownloaderPool(maxEntries: 4, maxPayloadBytes: maxPayloadBytes, configuration: config)
    }

    private static func makeTempCache() throws -> (ImageCache, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluginImageLoadingTests-\(UUID().uuidString)", isDirectory: true)
        let cache = try ImageCache(name: "test-\(UUID().uuidString)", cacheDirectoryURL: dir)
        return (cache, dir)
    }

    /// Simulates tvOS `TVImageCacheSerializer.original` (`originalDataUsed == true`, persists `original`).
    private struct OriginalDataUsedCacheSerializer: CacheSerializer {
        var originalDataUsed: Bool { true }

        func data(with image: KFCrossPlatformImage, original: Data?) -> Data? {
            original ?? image.kf.pngRepresentation()
        }

        func image(with data: Data, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
            DefaultImageProcessor.default.process(item: .data(data), options: options)
        }
    }

    // MARK: - Tests

    @Test("Downloader delegate decrypts before DownsamplingImageProcessor and preserves .cacheOriginalImage() across resizes")
    func decryptDownsampleAndCacheOriginalImage() async throws {
        let plainPNG = try Self.makePNG(width: 120, height: 80)
        let cipher = try Self.aes128CBCEncryptNoPadding(
            plainPNG,
            key: Data("0123456789abcdef".utf8),
            iv: Data("fedcba9876543210".utf8)
        )
        let policy = try Self.makePolicy()
        let (cache, cacheDir) = try Self.makeTempCache()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let seenAuthHeader = OSAllocatedUnfairLock(initialState: String?.none)
        let sessionID = UUID().uuidString
        DependenciesMockImageURLProtocol.register(sessionID: sessionID) { request in
            requestCount.withLock { $0 += 1 }
            seenAuthHeader.withLock { $0 = request.value(forHTTPHeaderField: "X-Source-Auth") }
            return .data(statusCode: 200, headers: [:], body: cipher)
        }
        defer { DependenciesMockImageURLProtocol.unregister(sessionID: sessionID) }

        let pool = Self.makePool(sessionID: sessionID)
        let url = URL(string: "https://img.example.invalid/poster.png")!
        let source = try #require(PluginImageLoading.source(for: url, policy: policy))
        let baseOptions: KingfisherOptionsInfo = [
            .targetCache(cache),
            .originalCache(cache),
            .cacheOriginalImage,
            .waitForCache,
            .scaleFactor(1)
        ] + PluginImageLoading.options(for: policy, downloaderPool: pool)

        // First fetch downsamples decrypted bytes to 30x20 and caches plain original data to disk.
        let first = try await KingfisherManager.shared.retrieveImage(
            with: source,
            options: baseOptions + [.processor(DownsamplingImageProcessor(size: CGSize(width: 30, height: 20)))]
        )
        #expect(Self.pixelSize(of: first.image) == CGSize(width: 30, height: 20))
        #expect(requestCount.withLock { $0 } == 1)
        #expect(seenAuthHeader.withLock { $0 } == "alpha")

        // Evict memory cache and request a larger 60x40 variant; must hit plain disk original without re-downloading.
        cache.clearMemoryCache()
        let second = try await KingfisherManager.shared.retrieveImage(
            with: source,
            options: baseOptions + [.processor(DownsamplingImageProcessor(size: CGSize(width: 60, height: 40)))]
        )
        #expect(Self.pixelSize(of: second.image) == CGSize(width: 60, height: 40))
        #expect(requestCount.withLock { $0 } == 1)
    }

    @Test("Original-data CacheSerializer (tvOS model) reloads decrypted image from disk after cold memory eviction")
    func originalDataSerializerDiskReloadWorks() async throws {
        let plainPNG = try Self.makePNG(width: 64, height: 64)
        let cipher = try Self.aes128CBCEncryptNoPadding(
            plainPNG,
            key: Data("0123456789abcdef".utf8),
            iv: Data("fedcba9876543210".utf8)
        )
        let policy = try Self.makePolicy()
        let (cache, cacheDir) = try Self.makeTempCache()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let sessionID = UUID().uuidString
        DependenciesMockImageURLProtocol.register(sessionID: sessionID) { _ in
            requestCount.withLock { $0 += 1 }
            return .data(statusCode: 200, headers: [:], body: cipher)
        }
        defer { DependenciesMockImageURLProtocol.unregister(sessionID: sessionID) }

        let pool = Self.makePool(sessionID: sessionID)
        let url = URL(string: "https://img.example.invalid/hero.png")!
        let source = try #require(PluginImageLoading.source(for: url, policy: policy))
        let options: KingfisherOptionsInfo = [
            .targetCache(cache),
            .cacheSerializer(OriginalDataUsedCacheSerializer()),
            .waitForCache,
            .scaleFactor(1)
        ] + PluginImageLoading.options(for: policy, downloaderPool: pool)

        let first = try await KingfisherManager.shared.retrieveImage(with: source, options: options)
        #expect(Self.pixelSize(of: first.image) == CGSize(width: 64, height: 64))
        #expect(requestCount.withLock { $0 } == 1)

        // Cold disk read must decode plain bytes stored by OriginalDataUsedCacheSerializer without network fallback.
        cache.clearMemoryCache()
        let second = try await KingfisherManager.shared.retrieveImage(with: source, options: options + [.onlyFromCache])
        #expect(Self.pixelSize(of: second.image) == CGSize(width: 64, height: 64))
        #expect(second.cacheType == .disk)
        #expect(requestCount.withLock { $0 } == 1)
    }

    @Test("HTTP 302 redirect strips old custom headers on third-party host and swaps rule on matched host")
    func redirectHeaderIsolationAndRuleSwitch() async throws {
        let plainPNG = try Self.makePNG(width: 32, height: 32)
        let cipherXOR = Self.xorPrefix(plainPNG, key: Data("fixture-xor-key".utf8), prefixLength: 64)
        let policy = try Self.makePolicy()
        let (cache, cacheDir) = try Self.makeTempCache()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let capturedHeaders = OSAllocatedUnfairLock(initialState: [String: [String: String]]())
        let sessionID = UUID().uuidString
        DependenciesMockImageURLProtocol.register(sessionID: sessionID) { request in
            let url = request.url!
            capturedHeaders.withLock { $0[url.absoluteString] = request.allHTTPHeaderFields ?? [:] }
            switch url.path {
            case "/to-third":
                return .redirect(location: "https://third.example.invalid/plain.png")
            case "/plain.png":
                return .data(statusCode: 200, headers: [:], body: plainPNG)
            case "/to-alt":
                return .redirect(location: "https://alt.example.invalid/xor.png")
            case "/xor.png":
                return .data(statusCode: 200, headers: [:], body: cipherXOR)
            default:
                return .data(statusCode: 404, headers: [:], body: Data())
            }
        }
        defer { DependenciesMockImageURLProtocol.unregister(sessionID: sessionID) }

        let pool = Self.makePool(sessionID: sessionID)
        let options: KingfisherOptionsInfo = [
            .targetCache(cache),
            .cacheMemoryOnly,
            .scaleFactor(1)
        ] + PluginImageLoading.options(for: policy, downloaderPool: pool)

        let thirdSource = try #require(PluginImageLoading.source(
            for: URL(string: "https://img.example.invalid/to-third")!,
            policy: policy
        ))
        let thirdResult = try await KingfisherManager.shared.retrieveImage(with: thirdSource, options: options)
        #expect(Self.pixelSize(of: thirdResult.image) == CGSize(width: 32, height: 32))
        let thirdHeaders = capturedHeaders.withLock { $0["https://third.example.invalid/plain.png"] ?? [:] }
        #expect(thirdHeaders["X-Source-Auth"] == nil)
        #expect(thirdHeaders["Referer"] == nil)

        let altSource = try #require(PluginImageLoading.source(
            for: URL(string: "https://img.example.invalid/to-alt")!,
            policy: policy
        ))
        let altResult = try await KingfisherManager.shared.retrieveImage(with: altSource, options: options)
        #expect(Self.pixelSize(of: altResult.image) == CGSize(width: 32, height: 32))
        let altHeaders = capturedHeaders.withLock { $0["https://alt.example.invalid/xor.png"] ?? [:] }
        #expect(altHeaders["X-Source-Auth"] == nil)
        #expect(altHeaders["Referer"] == nil)
        #expect(altHeaders["X-Alt-Ref"] == "beta")
    }

    @Test("Content-Length header guard and streaming byte ceiling cancel oversized downloads")
    func oversizedResponseGuards() async throws {
        let policy = try Self.makePolicy()
        let (cache, cacheDir) = try Self.makeTempCache()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let sessionID = UUID().uuidString
        DependenciesMockImageURLProtocol.register(sessionID: sessionID) { request in
            switch request.url?.path {
            case "/header-oversized":
                return .data(statusCode: 200, headers: ["Content-Length": "4096"], body: Data(repeating: 0x01, count: 16))
            case "/stream-oversized":
                return .chunked(statusCode: 200, chunks: [Data(repeating: 0x02, count: 80), Data(repeating: 0x03, count: 80)])
            default:
                return .data(statusCode: 404, headers: [:], body: Data())
            }
        }
        defer { DependenciesMockImageURLProtocol.unregister(sessionID: sessionID) }

        let pool = Self.makePool(sessionID: sessionID, maxPayloadBytes: 128)
        let options: KingfisherOptionsInfo = [
            .targetCache(cache),
            .cacheMemoryOnly
        ] + PluginImageLoading.options(for: policy, downloaderPool: pool)

        for path in ["/header-oversized", "/stream-oversized"] {
            let source = try #require(PluginImageLoading.source(
                for: URL(string: "https://img.example.invalid\(path)")!,
                policy: policy
            ))
            do {
                _ = try await KingfisherManager.shared.retrieveImage(with: source, options: options)
                Issue.record("Expected oversized payload at \(path) to fail")
            } catch {
                // Expected cancellation / response failure
            }
        }
    }

    @Test("Alternative sources across different decrypt rules resolve independently")
    func alternativeSourcesMixedRules() async throws {
        let plainPNG = try Self.makePNG(width: 40, height: 24)
        let cipherXOR = Self.xorPrefix(plainPNG, key: Data("fixture-xor-key".utf8), prefixLength: 64)
        let policy = try Self.makePolicy()
        let (cache, cacheDir) = try Self.makeTempCache()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let sessionID = UUID().uuidString
        DependenciesMockImageURLProtocol.register(sessionID: sessionID) { request in
            switch request.url?.host {
            case "img.example.invalid":
                return .data(statusCode: 404, headers: [:], body: Data())
            case "alt.example.invalid":
                return .data(statusCode: 200, headers: [:], body: cipherXOR)
            default:
                return .data(statusCode: 404, headers: [:], body: Data())
            }
        }
        defer { DependenciesMockImageURLProtocol.unregister(sessionID: sessionID) }

        let pool = Self.makePool(sessionID: sessionID)
        let primary = try #require(PluginImageLoading.source(
            for: URL(string: "https://img.example.invalid/missing.png")!,
            policy: policy
        ))
        let fallback = try #require(PluginImageLoading.source(
            for: URL(string: "https://alt.example.invalid/fallback.png")!,
            policy: policy
        ))

        let result = try await KingfisherManager.shared.retrieveImage(
            with: primary,
            options: [
                .targetCache(cache),
                .cacheMemoryOnly,
                .scaleFactor(1),
                .alternativeSources([fallback])
            ] + PluginImageLoading.options(for: policy, downloaderPool: pool)
        )
        #expect(Self.pixelSize(of: result.image) == CGSize(width: 40, height: 24))
    }

    @Test("Cache keys isolate matched rules, preserve plain URLs, and capability registration enables v1")
    func cacheKeyIsolationAndCapabilityRegistration() throws {
        let url = URL(string: "https://img.example.invalid/cover.jpg")!
        let plainURL = URL(string: "https://plain.example.invalid/cover.jpg")!

        let policyA = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(hosts: ["img.example.invalid"], headers: ["Referer": "https://a.example.invalid/"])
        ])))
        let policyB = try #require(PluginImageDataTransformer.compile(ManifestImageLoading(rules: [
            ManifestImageLoadingRule(hosts: ["img.example.invalid"], headers: ["Referer": "https://b.example.invalid/"])
        ])))

        let keyA = PluginImageLoading.cacheKey(for: url, policy: policyA)
        let keyB = PluginImageLoading.cacheKey(for: url, policy: policyB)
        #expect(keyA != keyB)
        #expect(keyA.hasPrefix("lpimg.v1."))
        #expect(!keyA.contains("a.example.invalid"))

        // Unmatched URL keeps its unmodified cache key.
        #expect(PluginImageLoading.cacheKey(for: plainURL, policy: policyA) == plainURL.cacheKey)
        #expect(PluginImageLoading.cacheKey(for: url, policy: nil) == url.cacheKey)

        PluginImageLoadingSupport.registerHostCapability()
        #expect(LiveParseHostImageCapabilities.imageLoadingVersion == 1)
    }
}

// MARK: - Isolated Mock URLProtocol

private final class DependenciesMockImageURLProtocol: URLProtocol {
    enum Action: Sendable {
        case data(statusCode: Int, headers: [String: String], body: Data)
        case chunked(statusCode: Int, chunks: [Data])
        case redirect(location: String)
    }

    private static let handlers = OSAllocatedUnfairLock(
        initialState: [String: @Sendable (URLRequest) -> Action]()
    )

    static func register(sessionID: String, handler: @escaping @Sendable (URLRequest) -> Action) {
        handlers.withLock { $0[sessionID] = handler }
    }

    static func unregister(sessionID: String) {
        handlers.withLock { _ = $0.removeValue(forKey: sessionID) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-KF-Test-Session") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let sessionID = request.value(forHTTPHeaderField: "X-KF-Test-Session"),
              let handler = Self.handlers.withLock({ $0[sessionID] }),
              let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        switch handler(request) {
        case .data(let statusCode, let headers, let body):
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                client?.urlProtocol(self, didLoad: body)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .chunked(let statusCode, let chunks):
            let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)

        case .redirect(let location):
            let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location]
            )!
            var nextRequest = URLRequest(url: URL(string: location)!)
            if let fields = request.allHTTPHeaderFields {
                for (name, value) in fields {
                    nextRequest.setValue(value, forHTTPHeaderField: name)
                }
            }
            client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)
        }
    }

    override func stopLoading() {}
}
