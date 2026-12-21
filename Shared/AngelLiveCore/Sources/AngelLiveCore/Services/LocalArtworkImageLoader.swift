import CoreGraphics
import Foundation
import ImageIO

public actor LocalArtworkImageLoader {
    public static let shared = LocalArtworkImageLoader()

    private let thumbnails = NSCache<NSString, CGImage>()

    private init() {
        thumbnails.countLimit = 128
        thumbnails.totalCostLimit = 16 * 1_024 * 1_024
    }

    /// Reads fresh file attributes on every request so replacing an icon at the
    /// same path invalidates the thumbnail even when the caller reuses its URL.
    public func thumbnail(for fileURL: URL, maxPixelSize: Int) -> CGImage? {
        guard !Task.isCancelled, fileURL.isFileURL, maxPixelSize > 0 else { return nil }
        assert(!Thread.isMainThread)
        let path = fileURL.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? Int, !Task.isCancelled else { return nil }
        let key = "\(maxPixelSize):\(size):\(modified.timeIntervalSinceReferenceDate.bitPattern):\(path)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }

        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary), !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
