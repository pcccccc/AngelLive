import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import AngelLiveCore

@Suite("Local artwork thumbnails")
@MainActor
struct LocalArtworkImageLoaderTests {
    @Test("Downsampling and reuse respect pixel size, modification time and file length")
    func thumbnailInvalidation() async throws {
        let url = URL.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let loader = LocalArtworkImageLoader.shared
        let landscape = try png(width: 320, height: 160)
        try landscape.write(to: url)
        let first = try #require(await loader.thumbnail(for: url, maxPixelSize: 80))
        #expect(first.width == 80 && first.height == 40)
        let cached = await loader.thumbnail(for: url, maxPixelSize: 80)
        #expect(cached === first)
        let smaller = try #require(await loader.thumbnail(for: url, maxPixelSize: 40))
        #expect(smaller.width == 40 && smaller.height == 20)

        let stamp = Date(timeIntervalSinceReferenceDate: 1_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        let touched = try #require(await loader.thumbnail(for: url, maxPixelSize: 80))
        #expect(touched !== first)
        let portrait = try png(width: 200, height: 800)
        try #require(landscape.count != portrait.count)
        try portrait.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        let replaced = try #require(await loader.thumbnail(for: url, maxPixelSize: 80))
        #expect(replaced.width == 20 && replaced.height == 80)
    }

    @Test("Cancelled requests cannot return a cached image and invalid files are never cached")
    func unavailableOrCancelled() async throws {
        let loader = LocalArtworkImageLoader.shared
        let remote = try #require(URL(string: "https://source.example.invalid/image.png"))
        #expect(await loader.thumbnail(for: remote, maxPixelSize: 32) == nil)
        let url = URL.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await loader.thumbnail(for: url, maxPixelSize: 32) == nil)
        try Data("invalid".utf8).write(to: url)
        #expect(await loader.thumbnail(for: url, maxPixelSize: 32) == nil)
        try png(width: 64, height: 64).write(to: url)
        #expect(await loader.thumbnail(for: url, maxPixelSize: 0) == nil)
        try #require(await loader.thumbnail(for: url, maxPixelSize: 32) != nil)
        let request = Task { @MainActor in
            await loader.thumbnail(for: url, maxPixelSize: 32)
        }
        request.cancel()
        #expect(await request.value == nil)
    }

    private func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
