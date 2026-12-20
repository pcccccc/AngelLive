import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public actor PlatformAppearanceAssetCache {
    public static let shared = PlatformAppearanceAssetCache(
        directory: PlatformAppearanceStore.defaultDirectory.appendingPathComponent("PlatformAppearanceAssets", isDirectory: true)
    )

    public enum Kind: Sendable {
        case logo, background

        var maximumDimension: Int { self == .logo ? 512 : 1_600 }
    }

    public enum AssetError: Error {
        case invalidImage
        case exceedsSizeLimit
        case invalidIdentifier
        case integrityMismatch
    }

    static let maximumBytes = 1_500_000
    private let directory: URL
    private let previewAssets: [String: Data]
    private let decodedImages = NSCache<NSString, CGImage>()
    private struct VerifiedFile: Equatable {
        let modified: Date
        let size: Int
        let fileNumber: UInt64?
    }
    private var verifiedFiles: [String: VerifiedFile] = [:]

    public init(directory: URL) {
        self.init(directory: directory, previewAssets: [:])
    }

    init(directory: URL, previewAssets: [String: Data]) {
        self.directory = directory
        self.previewAssets = previewAssets
        #if os(macOS)
        decodedImages.totalCostLimit = 64 * 1024 * 1024
        #else
        decodedImages.totalCostLimit = 24 * 1024 * 1024
        #endif
    }

    public func importImage(_ data: Data, kind: Kind) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { throw AssetError.invalidImage }
        return try importImage(source, kind: kind)
    }

    public func importImage(at url: URL, kind: Kind) throws -> String {
        let hasSecurityAccess = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityAccess { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { throw AssetError.invalidImage }
        return try importImage(source, kind: kind)
    }

    private func importImage(_ source: CGImageSource, kind: Kind) throws -> String {
        var dimension = kind.maximumDimension
        while true {
            try Task.checkCancellation()
            guard let image = Self.thumbnail(source, dimension: dimension) else { throw AssetError.invalidImage }
            let hasAlpha = [.premultipliedFirst, .premultipliedLast, .first, .last, .alphaOnly].contains(image.alphaInfo)
            let format: UTType = kind == .logo || hasAlpha ? .png : .jpeg
            let encoded = try Self.encode(image, as: format)
            if encoded.count <= Self.maximumBytes {
                let data = try Self.stripMetadataIfNeeded(encoded)
                let id = Self.assetID(for: data)
                try write(data, id: id)
                return id
            }
            guard dimension > 128 else { throw AssetError.exceedsSizeLimit }
            dimension = max(128, dimension * 3 / 4)
        }
    }

    func storeDownloaded(_ data: Data, assetID: String) throws {
        try Self.validate(data, assetID: assetID)
        try write(data, id: assetID)
    }

    func data(for assetID: String) throws -> Data? {
        // Sync and theme export always verify the bytes they will send.
        try readAsset(assetID, forDisplay: false)
    }

    private func readAsset(_ assetID: String, forDisplay: Bool) throws -> Data? {
        guard let url = fileURL(for: assetID) else { throw AssetError.invalidIdentifier }
        if let data = previewAssets[assetID] { return data }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let data = try Self.readBoundedFile(url, size: attributes[.size] as? Int)
        let stamp = (attributes[.modificationDate] as? Date).map {
            VerifiedFile(modified: $0, size: data.count, fileNumber: attributes[.systemFileNumber] as? UInt64)
        }
        if forDisplay, let stamp, verifiedFiles[assetID] == stamp { return data }
        guard Self.assetID(for: data) == assetID else {
            verifiedFiles[assetID] = nil
            throw AssetError.integrityMismatch
        }
        verifiedFiles[assetID] = stamp
        return data
    }

    public func image(for assetID: String) -> CGImage? {
        let key = assetID as NSString
        if let image = decodedImages.object(forKey: key) { return image }
        guard let data = try? readAsset(assetID, forDisplay: true), let image = Self.displayImage(data) else { return nil }
        decodedImages.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// Keep unreferenced files for a grace period so an import and its snapshot update can overlap cleanup.
    func removeOrphans(retaining assetIDs: Set<String>, olderThan cutoff: Date) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        for url in urls where Self.isValidID(url.lastPathComponent) && !assetIDs.contains(url.lastPathComponent) {
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
            if let modified = values.contentModificationDate, modified < cutoff {
                try FileManager.default.removeItem(at: url)
                verifiedFiles.removeValue(forKey: url.lastPathComponent)
                decodedImages.removeObject(forKey: url.lastPathComponent as NSString)
            }
        }
    }

    static func validate(_ data: Data, assetID: String) throws {
        guard Self.isValidID(assetID) else { throw AssetError.invalidIdentifier }
        guard data.count <= Self.maximumBytes else { throw AssetError.exceedsSizeLimit }
        guard Self.assetID(for: data) == assetID else { throw AssetError.integrityMismatch }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let format = CGImageSourceGetType(source) as String?,
              [UTType.jpeg.identifier, UTType.png.identifier].contains(format),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...Kind.background.maximumDimension).contains(width),
              (1...Kind.background.maximumDimension).contains(height),
              thumbnail(source, dimension: Kind.background.maximumDimension) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw AssetError.invalidImage }
    }

    static func containsSensitiveImageMetadata(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return true }
        let keys = [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary,
                    kCGImagePropertyTIFFDictionary, kCGImagePropertyExifAuxDictionary,
                    kCGImagePropertyIPTCDictionary]
        if keys.contains(where: { properties[$0] != nil }) { return true }
        // Also catch EXIF or XMP blocks that ImageIO didn't expose as properties.
        if CGImageSourceGetType(source) as String? == UTType.jpeg.identifier {
            return data.range(of: Data([0xff, 0xe1])) != nil
        }
        return ["eXIf", "iTXt", "tEXt", "zTXt"].contains { data.range(of: Data($0.utf8)) != nil }
    }

    static func stripMetadataIfNeeded(_ data: Data) throws -> Data {
        guard containsSensitiveImageMetadata(data) else { return data }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String? else { throw AssetError.invalidImage }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var pixels = data
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, orientation != 1 {
            // Bake the display transform into the pixels before removing the orientation tag.
            guard let image = displayImage(data) else { throw AssetError.invalidImage }
            pixels = try encode(image, as: identifier == UTType.png.identifier ? .png : .jpeg)
        }
        let clean: Data
        switch identifier {
        case UTType.jpeg.identifier:
            // Even a new bitmap destination can write EXIF pixel dimensions. Replace the
            // metadata without recompressing the JPEG or changing the cached original.
            let output = NSMutableData()
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: CGImageMetadataCreateMutable(),
                kCGImageMetadataShouldExcludeGPS: true,
                kCGImageMetadataShouldExcludeXMP: true
            ]
            guard let input = CGImageSourceCreateWithData(pixels as CFData, nil),
                  let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil),
                  CGImageDestinationCopyImageSource(destination, input, options as CFDictionary, nil)
            else { throw AssetError.invalidImage }
            clean = output as Data
        case UTType.png.identifier:
            clean = try strippingPNGMetadata(pixels)
        default:
            throw AssetError.invalidImage
        }
        guard clean.count <= maximumBytes else { throw AssetError.exceedsSizeLimit }
        guard !containsSensitiveImageMetadata(clean) else { throw AssetError.invalidImage }
        return clean
    }

    // ImageIO's metadata replacement can preserve a PNG eXIf chunk. Each PNG chunk
    // has its own checksum, so the pixel and color chunks can be copied unchanged.
    private static func strippingPNGMetadata(_ data: Data) throws -> Data {
        var result = Data(data.prefix(8))
        var offset = data.startIndex + 8
        while offset + 12 <= data.endIndex {
            let length = data.withUnsafeBytes {
                Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset - data.startIndex, as: UInt32.self)))
            }
            let end = offset + 12 + length
            guard end <= data.endIndex else { throw AssetError.invalidImage }
            let type = String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if !["eXIf", "iTXt", "tEXt", "zTXt"].contains(type) {
                result.append(data[offset..<end])
            }
            if type == "IEND" { return result }
            offset = end
        }
        throw AssetError.invalidImage
    }

    private func write(_ data: Data, id: String) throws {
        guard let url = fileURL(for: id) else { throw AssetError.invalidIdentifier }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        verifiedFiles.removeValue(forKey: id)
    }

    private func fileURL(for assetID: String) -> URL? {
        guard Self.isValidID(assetID) else { return nil }
        return directory.appendingPathComponent(assetID, isDirectory: false)
    }

    static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func digest(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func assetID(for data: Data) -> String {
        String(digest(for: data).prefix(32))
    }

    static func readBoundedFile(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        return try readBoundedFile(url, size: values.fileSize)
    }

    private static func readBoundedFile(_ url: URL, size: Int?) throws -> Data {
        guard let size, size <= maximumBytes else { throw AssetError.exceedsSizeLimit }
        let data = try Data(contentsOf: url)
        guard data.count <= maximumBytes else { throw AssetError.exceedsSizeLimit }
        return data
    }

    private static func displayImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, dimension: Kind.background.maximumDimension)
    }

    private static func thumbnail(_ source: CGImageSource, dimension: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: dimension
        ] as CFDictionary)
    }

    private static func encode(_ image: CGImage, as format: UTType) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.identifier as CFString, 1, nil)
        else { throw AssetError.invalidImage }
        let properties: CFDictionary? = format == .jpeg
            ? [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary
            : nil
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw AssetError.invalidImage }
        return data as Data
    }
}
