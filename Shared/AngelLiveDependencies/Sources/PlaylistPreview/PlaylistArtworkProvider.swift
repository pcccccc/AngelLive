import AngelLiveCore
import CryptoKit
import Foundation
import ImageIO
import Kingfisher
import UniformTypeIdentifiers

public struct PlaylistArtwork: Sendable, CacheCostCalculable {
    public let image: CGImage
    public let palette: LogoPalette
    public let trimmed: CGImage?
    let lightMatte: CGImage?

    public init(image: CGImage) {
        self.image = image
        palette = .sample(image)
        trimmed = palette.cropped(image)
        lightMatte = trimmed.flatMap { [palette] in palette.normalizingLightMatte($0) }
    }

    public var cacheCost: Int {
        image.bytesPerRow * image.height + (lightMatte.map { $0.bytesPerRow * $0.height } ?? 0)
    }
}

private extension LogoPalette {
    /// 极浅色边缘先按各通道白点归一，避免乘底色后留下较暗的矩形。纯白台标复用原图。
    func normalizingLightMatte(_ image: CGImage) -> CGImage? {
        guard blendsLightMatte, let matte else { return nil }
        let white = [matte.red, matte.green, matte.blue].map { max(1, Int(($0 * 255).rounded())) }
        guard white.contains(where: { $0 < 255 }),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        for offset in stride(from: 0, to: image.height * context.bytesPerRow, by: 4) {
            for component in 0..<3 {
                let scaled = (Int(pixels[offset + component]) * 255 + white[component] / 2) / white[component]
                pixels[offset + component] = min(pixels[offset + 3], UInt8(clamping: scaled))
            }
        }
        return context.makeImage()
    }
}

public struct PlaylistProgrammePoster: Sendable {
    public let image: CGImage
    public let candidate: PreviewCandidate
    public let needsSoftBackdrop: Bool
    public let expiresAt: Date
}

public actor PlaylistArtworkProvider: ProgrammePosterProviding {
    public static let shared = PlaylistArtworkProvider()
    public enum Failure: Error, Sendable { case invalidImage, invalidURL, tooLarge }
    typealias Loader = @Sendable (URL) async throws -> Data
    private typealias Authorization = @Sendable () async throws -> Bool

    private struct Work {
        let id: UUID
        let task: Task<PlaylistArtwork, Error>
        var observers: Set<UUID>
    }

    private let memory: Kingfisher.MemoryStorage.Backend<PlaylistArtwork>
    private let directory: URL?
    private var storage: Kingfisher.DiskStorage.Backend<Data>?
    private let load: Loader
    private var running: [String: Work] = [:]
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var generation = UUID()
    private var clearing = false

    init(directory: URL? = nil, load: @escaping Loader = { try await PlaylistLogoDownload.data(from: $0) }) {
        self.directory = directory
        self.load = load
        #if os(tvOS)
        let megabytes = 12
        #elseif os(macOS)
        let megabytes = 32
        #else
        let megabytes = 16
        #endif
        memory = Kingfisher.MemoryStorage.Backend(config: .init(totalCostLimit: megabytes << 20))
    }

    private func disk() throws -> Kingfisher.DiskStorage.Backend<Data> {
        if let storage { return storage }
        var config = Kingfisher.DiskStorage.Config(name: "PlaylistArtwork-v1", sizeLimit: 32 << 20, directory: directory)
        config.expiration = .days(1)
        let backend = try Kingfisher.DiskStorage.Backend<Data>(config: config)
        storage = backend
        return backend
    }

    public nonisolated var cacheBridge: CacheMaintenanceService.AsyncCacheBridge {
        .init(measure: { try await self.cacheBytes() }, clear: { try await self.clearCache() })
    }

    public func cacheBytes() throws -> Int64 { Int64(try disk().totalSize()) }

    public func clearMemory() { memory.removeAll() }

    public func clearCache() async throws {
        guard !clearing else { throw CancellationError() }
        clearing = true
        defer { clearing = false }
        generation = UUID()
        let jobs = Array(running.values)
        for job in jobs { job.task.cancel() }
        for job in jobs { _ = await job.task.result }
        running.removeAll()
        memory.removeAll()
        try disk().removeAll()
    }

    static func bucket(_ requested: Int) -> Int {
        [64, 128, 256, 384, 512, 768, 960].first { $0 >= requested } ?? 960
    }

    static func cacheKey(url: URL, instanceID: UUID, revision: String, scope: String, pixels: Int) -> String {
        let parts = ["v1", scope, instanceID.uuidString, revision, url.absoluteString, String(bucket(pixels))]
        let data = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return Data(SHA256.hash(data: Data(data.utf8))).base64EncodedString()
    }

    /// 同一资源可在头像和主卡之间复用。只缓存缩放后的首帧，不持有下载原文。
    public func artwork(url: URL, instanceID: UUID, revision: String, scope: String, pixels: Int) async throws -> PlaylistArtwork {
        try await loadArtwork(url: url, instanceID: instanceID, revision: revision, scope: scope, pixels: pixels,
                              isPoster: false)
    }

    public func poster(for identity: PreviewIdentity, programme: GuideProgramme) async throws -> PreviewCandidate? {
        try await programmePoster(for: identity, programme: programme)?.candidate
    }

    public func programmePoster(for identity: PreviewIdentity, programme: GuideProgramme,
                                repository: GuideRepository = .shared, store: PreviewSnapshotStore = .shared)
        async throws -> PlaylistProgrammePoster? {
        let state = await store.state
        let epoch = generation
        guard !state.paused, !clearing, let end = programme.endUTC, let ref = programme.iconReference,
              let request = try await repository.programmePosterRequest(for: identity, programme: programme, settings: state.settings),
              await store.state == state, epoch == generation else { return nil }
        let url = request.url
        let revision = "poster:" + identity.sourceRevision + identity.contentRevision + ref
        let authorize: Authorization = {
            guard try await repository.programmePosterURL(for: identity, programme: programme,
                                                          settings: state.settings) == url else { return false }
            return await store.state == state
        }
        let item = try await loadArtwork(url: url, instanceID: identity.key.instanceID, revision: revision,
                                         scope: identity.key.scope, pixels: 960, isPoster: true, authorize: authorize)
        guard try await authorize(), epoch == generation else { return nil }
        let interval = DateInterval(start: Date(timeIntervalSince1970: Double(programme.startUTC)),
                                    end: Date(timeIntervalSince1970: Double(end)))
        let size = CGSize(width: item.image.width, height: item.image.height)
        let key = Self.cacheKey(url: url, instanceID: identity.key.instanceID, revision: revision,
                                scope: identity.key.scope, pixels: 960)
        let candidate = PreviewCandidate(level: .programmePoster, identity: identity, reference: key, capturedAt: .now,
                                         programme: interval, pixels: size, purgeGeneration: state.purgeGeneration,
                                         isExternalPoster: request.isExternal)
        return .init(image: item.image, candidate: candidate,
                     needsSoftBackdrop: item.image.width * 9 != item.image.height * 16, expiresAt: interval.end)
    }

    private func loadArtwork(url: URL, instanceID: UUID, revision: String, scope: String, pixels: Int,
                             isPoster: Bool, authorize: Authorization? = nil) async throws -> PlaylistArtwork {
        guard !clearing else { throw CancellationError() }
        try Task.checkCancellation()
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil, url.host?.isEmpty == false else { throw Failure.invalidURL }
        let key = Self.cacheKey(url: url, instanceID: instanceID, revision: revision, scope: scope, pixels: pixels)
        if let hit = memory.value(forKey: key, extendingExpiration: .none) { return hit }
        let observer = UUID()
        let work: Work
        if var existing = running[key], !existing.task.isCancelled {
            existing.observers.insert(observer)
            running[key] = existing
            work = existing
        } else {
            let id = UUID()
            let epoch = generation
            let task = Task(priority: .utility) {
                try await self.retrieve(url, key: key, pixels: Self.bucket(pixels), epoch: epoch, id: id,
                                        isPoster: isPoster, authorize: authorize)
            }
            work = Work(id: id, task: task, observers: [observer])
            running[key] = work
        }
        let epoch = generation
        return try await withTaskCancellationHandler {
            let value = try await work.task.value
            try Task.checkCancellation()
            guard generation == epoch else { throw CancellationError() }
            return value
        } onCancel: {
            Task { await self.release(key: key, id: work.id, observer: observer) }
        }
    }

    private func release(key: String, id: UUID, observer: UUID) {
        guard running[key]?.id == id else { return }
        running[key]?.observers.remove(observer)
        if running[key]?.observers.isEmpty == true { running[key]?.task.cancel() }
    }

    private func retrieve(_ url: URL, key: String, pixels: Int, epoch: UUID, id: UUID,
                          isPoster: Bool, authorize: Authorization?) async throws -> PlaylistArtwork {
        if active >= 2 {
            await withCheckedContinuation { waiters.append($0) }
        } else { active += 1 }
        defer {
            if running[key]?.id == id { running[key] = nil }
            if waiters.isEmpty { active -= 1 } else { waiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard generation == epoch else { throw CancellationError() }
        let backend = try disk()
        if let data = try backend.value(forKey: key, extendingExpiration: .none) {
            if let hit = try? Self.decode(data, pixels: pixels, isPoster: isPoster) {
                memory.store(value: hit, forKey: key)
                return hit
            }
            try backend.remove(forKey: key)
        }
        // 等待下载名额期间可能换档或撤权，实际发起请求前再确认一次。
        if let authorize, try await authorize() == false { throw CancellationError() }
        try Task.checkCancellation()
        guard generation == epoch else { throw CancellationError() }
        let data = try await load(url)
        try Task.checkCancellation()
        guard generation == epoch else { throw CancellationError() }
        guard data.count <= 2 << 20 else { throw Failure.tooLarge }
        let result = try Self.decode(data, pixels: pixels, isPoster: isPoster)
        try Task.checkCancellation()
        let preview = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(preview, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.invalidImage }
        CGImageDestinationAddImage(destination, result.image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.invalidImage }
        try Task.checkCancellation()
        try backend.store(value: preview as Data, forKey: key,
                          writeOptions: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        _ = try backend.removeSizeExceededValues()
        memory.store(value: result, forKey: key)
        return result
    }

    static func decode(_ data: Data, pixels: Int, isPoster: Bool) throws -> PlaylistArtwork {
        guard data.count <= 2 << 20 else { throw Failure.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { throw Failure.invalidImage }
        guard width <= 12_000_000 / height else { throw Failure.tooLarge }
        if isPoster {
            let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            let (w, h) = rotated ? (height, width) : (width, height)
            guard w >= 320, h >= 180, (1.4...2.1).contains(Double(w) / Double(h)) else { throw Failure.invalidImage }
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary) else { throw Failure.invalidImage }
        return .init(image: image)
    }
}
