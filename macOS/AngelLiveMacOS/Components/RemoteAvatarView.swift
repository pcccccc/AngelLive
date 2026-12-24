import SwiftUI
import AppKit
import ImageIO
import Kingfisher
import AngelLiveCore

struct RemoteAvatarView<Placeholder: View>: View {
    let url: URL?
    let size: CGFloat
    let liveType: LiveType?
    let placeholder: Placeholder

    @Environment(\.displayScale) private var displayScale
    @State private var loadState: LoadState = .idle

    private struct Request: Equatable {
        let url: URL?
        let pixelSize: Int
        let liveType: LiveType?
        let ruleFingerprint: String
    }

    init(
        url: URL?,
        size: CGFloat,
        liveType: LiveType? = nil,
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.url = url
        self.size = size
        self.liveType = liveType
        self.placeholder = placeholder()
    }

    var body: some View {
        let ruleFingerprint = url.flatMap { target in
            liveType.flatMap { PlatformHostBehavior.imageLoadingRule(for: $0, url: target)?.cacheKeyFingerprint }
        } ?? "plain"
        let request = Request(
            url: url,
            pixelSize: max(1, Int(ceil(size * displayScale))),
            liveType: liveType,
            ruleFingerprint: ruleFingerprint
        )
        Group {
            switch loadState {
            case .idle, .failed:
                placeholder
            case .staticImage(let image):
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            case .animated(let data, let cacheKey):
                KFAnimatedImage.data(data, cacheKey: cacheKey)
                    .configure { view in
                        view.framePreloadCount = 2
                    }
                    .placeholder { placeholder }
                    .aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: request) {
            await resolveAvatar(pixelSize: request.pixelSize, ruleFingerprint: request.ruleFingerprint)
        }
    }

    private func resolveAvatar(pixelSize: Int, ruleFingerprint: String) async {
        guard let url else { loadState = .failed; return }
        loadState = .idle
        do {
            let avatar = try await RemoteAvatarDataLoader.shared.avatar(
                for: url,
                pixelSize: pixelSize,
                liveType: liveType
            )
            guard !Task.isCancelled else { return }
            switch avatar {
            case .bitmap(let image):
                loadState = .staticImage(NSImage(cgImage: image, size: .zero))
            case .animated(let data):
                let cacheKey = ruleFingerprint == "plain"
                    ? url.absoluteString
                    : "\(ruleFingerprint).\(url.absoluteString)"
                loadState = .animated(data: data, cacheKey: cacheKey)
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadState = .failed
        }
    }

    private enum LoadState {
        case idle
        case staticImage(NSImage)
        case animated(data: Data, cacheKey: String)
        case failed
    }
}

actor RemoteAvatarDataLoader {
    static let shared = RemoteAvatarDataLoader()

    enum Avatar: Sendable {
        case bitmap(CGImage)
        case animated(Data)
    }

    private struct FlightKey: Hashable {
        let url: URL
        let ruleFingerprint: String
    }

    private lazy var thumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 256
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()

    private let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 256
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()
    private var inFlightTasks: [FlightKey: Task<Data, Error>] = [:]

    func avatar(for url: URL, pixelSize: Int, liveType: LiveType? = nil) async throws -> Avatar {
        try Task.checkCancellation()
        let policy = liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
        let ruleFingerprint = policy?.matchingRule(for: url)?.cacheKeyFingerprint ?? "plain"
        let key = "avatar:\(ruleFingerprint):\(pixelSize):\(url.absoluteString)" as NSString
        if let image = thumbnails.object(forKey: key) { return .bitmap(image) }
        let data = try await data(for: url, policy: policy, ruleFingerprint: ruleFingerprint)
        try Task.checkCancellation()
        if data.kf.imageFormat == .GIF { return .animated(data) }
        guard let image = thumbnail(key: key, pixelSize: pixelSize, source: {
            CGImageSourceCreateWithData(data as CFData, nil)
        }) else { throw URLError(.cannotDecodeContentData) }
        return .bitmap(image)
    }

    func remoteIcon(for url: URL, pixelSize: Int, revision: UInt) async throws -> CGImage? {
        try Task.checkCancellation()
        let key = "icon:\(revision):\(pixelSize):\(url.absoluteString)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        let (data, response) = try await URLSession.shared.data(from: url)
        try Task.checkCancellation()
        if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            throw URLError(.badServerResponse)
        }
        return thumbnail(key: key, pixelSize: pixelSize) {
            CGImageSourceCreateWithData(data as CFData, nil)
        }
    }

    func playlistIcon(for instance: PlaylistInstance, pixelSize: Int, revision: UInt) -> CGImage? {
        guard !Task.isCancelled, let url = PlaylistIconCache.cachedFileURL(for: instance) else { return nil }
        return localImage(at: url, pixelSize: pixelSize, revision: revision)
    }

    func localImage(at url: URL, pixelSize: Int, revision: UInt) -> CGImage? {
        guard url.isFileURL else { return nil }
        let key = "file:\(revision):\(pixelSize):\(url.absoluteString)" as NSString
        return thumbnail(key: key, pixelSize: pixelSize) {
            CGImageSourceCreateWithURL(url as CFURL, nil)
        }
    }

    func localArtwork(at url: URL, pixels: CGSize, fillsSlot: Bool) -> CGImage? {
        guard !Task.isCancelled, url.isFileURL else { return nil }
        let key = "artwork:\(pixels.width)x\(pixels.height):\(fillsSlot):\(url.absoluteString)" as NSString
        if let image = thumbnails.object(forKey: key) { return image }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var longEdge = max(pixels.width, pixels.height)
        if let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = metadata[kCGImagePropertyPixelWidth] as? CGFloat, width > 0,
           let height = metadata[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 {
            let rotated = (5...8).contains(metadata[kCGImagePropertyOrientation] as? Int ?? 1)
            let scaleX = pixels.width / (rotated ? height : width)
            let scaleY = pixels.height / (rotated ? width : height)
            longEdge = max(width, height) * min(1, fillsSlot ? max(scaleX, scaleY) : min(scaleX, scaleY))
        }
        return thumbnail(key: key, pixelSize: max(1, Int(ceil(longEdge)))) { source }
    }

    private func thumbnail(key: NSString, pixelSize: Int, source: () -> CGImageSource?) -> CGImage? {
        guard !Task.isCancelled, pixelSize > 0 else { return nil }
        // Shared network requests can finish for several consumers at once.
        if let cached = thumbnails.object(forKey: key) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize
        ]
        guard let source = source(),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    func data(
        for url: URL,
        policy: ResolvedPluginImageLoadingPolicy? = nil,
        ruleFingerprint: String = "plain"
    ) async throws -> Data {
        let cacheKey = "data:\(ruleFingerprint):\(url.absoluteString)" as NSString
        if let cachedData = cache.object(forKey: cacheKey) {
            return cachedData as Data
        }

        let flightKey = FlightKey(url: url, ruleFingerprint: ruleFingerprint)
        if let task = inFlightTasks[flightKey] {
            return try await task.value
        }

        let task = Task<Data, Error> {
            try await PluginImageFetchClient.shared.fetchImageData(
                from: url,
                policy: policy,
                timeoutInterval: 20
            )
        }

        inFlightTasks[flightKey] = task
        defer { inFlightTasks[flightKey] = nil }

        let data = try await task.value
        cache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
        return data
    }
}
