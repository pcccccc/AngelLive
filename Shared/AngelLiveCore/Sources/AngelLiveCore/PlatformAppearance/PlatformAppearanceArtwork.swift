import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

public struct PlatformAppearanceLibrary: Sendable {
    public let store: PlatformAppearanceStore
    let artwork: PlatformAppearanceArtworkLoader
    let assets: PlatformAppearanceAssetCache
}

public extension EnvironmentValues {
    @Entry var platformAppearanceLibrary: PlatformAppearanceLibrary?
}

struct PlatformAppearanceArtwork: Sendable {
    let wordmark: CGImage?
    let smallWordmark: CGImage?
    let square: CGImage?
    let dominantColor: PlatformRGBAColor?

    init(wordmark: CGImage?, smallWordmark: CGImage? = nil, square: CGImage?, dominantColor: PlatformRGBAColor?) {
        self.wordmark = wordmark
        self.smallWordmark = smallWordmark
        self.square = square
        self.dominantColor = dominantColor
    }
}

actor PlatformAppearanceArtworkLoader {
    static let shared = PlatformAppearanceArtworkLoader()

    private let storage: LiveParsePluginStorage?

    init(storage: LiveParsePluginStorage? = nil) {
        self.storage = storage
    }

    private struct Key: Hashable {
        let pluginID: String
        let dark: Bool
        let revision: UInt
        let isPlaylist: Bool
        let playlistIconURL: URL?
        let includesWordmark: Bool
    }

    private var cache: [Key: PlatformAppearanceArtwork] = [:]

    func artwork(
        pluginID: String, liveType: LiveType, dark: Bool, revision: UInt, includesWordmark: Bool
    ) -> PlatformAppearanceArtwork {
        // Use the standard text and surface fallback, even if a stale plugin directory exists.
        if DirectStreamPlatformIdentity.isDirectStream(liveType) {
            return PlatformAppearanceArtwork(wordmark: nil, square: nil, dominantColor: nil)
        }
        let isPlaylist = PlaylistPlatformIdentity.isPlaylist(liveType)
        let playlistURL = isPlaylist && storage == nil
            ? PlaylistInstanceStore.shared.instance(for: liveType).flatMap(PlaylistIconCache.cachedFileURL)
            : nil
        let key = Key(pluginID: pluginID, dark: dark, revision: revision, isPlaylist: isPlaylist,
                      playlistIconURL: playlistURL, includesWordmark: includesWordmark)
        if let existing = cache[key] { return existing }

        let wordmark: CGImage?
        let smallWordmark: CGImage?
        let square: CGImage?
        let squareURL: URL?
        if isPlaylist {
            wordmark = nil
            smallWordmark = nil
            squareURL = playlistURL
            square = playlistURL.flatMap { Self.decode($0, dimension: 256) }
        } else {
            let versions = (storage ?? LiveParsePlugins.shared.storage).listInstalledVersions(pluginId: pluginID)
                .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }
            if includesWordmark {
                let wordmarkNames = dark
                    ? ["tv_\(pluginID)_big_dark", "tv_\(pluginID)_big"]
                    : ["tv_\(pluginID)_big", "tv_\(pluginID)_big_dark"]
                let smallWordmarkNames = dark
                    ? ["tv_\(pluginID)_small_dark", "tv_\(pluginID)_small"]
                    : ["tv_\(pluginID)_small", "tv_\(pluginID)_small_dark"]
                wordmark = Self.firstArtwork(in: versions, names: wordmarkNames, dimension: 768)?.0
                smallWordmark = Self.firstArtwork(in: versions, names: smallWordmarkNames, dimension: 768)
                    .map { Self.trimTransparentPadding($0.0) }
            } else {
                wordmark = nil
                smallWordmark = nil
            }
            let squareNames = ["pad_live_card_", "live_card_", "mini_live_card_"].map { $0 + pluginID }
            (square, squareURL) = Self.firstArtwork(in: versions, names: squareNames, dimension: 256)
                .map { ($0.0, $0.1) } ?? (nil, nil)
        }
        let result = PlatformAppearanceArtwork(
            wordmark: wordmark, smallWordmark: smallWordmark, square: square,
            dominantColor: square.flatMap {
                PlatformIconDominantColor.extract(from: $0, cacheKey: squareURL.map { "grid|\($0.path)|\(revision)" })
            }
        )
        if cache.count >= 48 { cache.removeAll(keepingCapacity: true) }
        cache[key] = result
        return result
    }

    /// 小字标可能沿用整张卡片的透明画布。仅用 RGBA 副本定位边界，保留原图像素和色彩空间。
    static func trimTransparentPadding(_ image: CGImage, alphaThreshold: UInt8 = 8, margin: Int = 2) -> CGImage {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return image }

        var minX = width, minY = height
        var maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where pixels[row + x * 4 + 3] > alphaThreshold {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = y
            }
        }
        guard maxY >= 0 else { return image }
        let padding = min(max(margin, 0), max(width, height))
        let left = max(0, minX - padding)
        let top = max(0, minY - padding)
        let right = min(width, maxX + 1 + padding)
        let bottom = min(height, maxY + 1 + padding)
        guard left > 0 || top > 0 || right < width || bottom < height else { return image }
        let bounds = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        return image.cropping(to: bounds) ?? image
    }

    private static func firstArtwork(in versions: [URL], names: [String], dimension: Int) -> (CGImage, URL)? {
        for version in versions {
            let assets = version.appendingPathComponent("assets", isDirectory: true)
            for name in names {
                let url = assets.appendingPathComponent(name).appendingPathExtension("png")
                if let image = decode(url, dimension: dimension) { return (image, url) }
            }
        }
        return nil
    }

    private static func decode(_ url: URL, dimension: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: dimension
        ] as CFDictionary)
    }
}
