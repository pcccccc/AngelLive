import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AngelLiveDependencies

private actor ArtworkFeed {
    var count = 0
    let data: Data
    init(_ data: Data) { self.data = data }
    func fetch() -> Data { count += 1; return data }
}

struct LogoPaletteTests {
    private func image(width: Int = 128, height: Int = 64, base: CGFloat? = nil,
                       foreground: CGColor? = nil) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: width * 4, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        canvas.clear(rect)
        if let base {
            canvas.setFillColor(gray: base, alpha: 1)
            canvas.fill(rect)
        }
        if let foreground {
            canvas.setFillColor(foreground)
            canvas.fill(rect.insetBy(dx: rect.width / 4, dy: rect.height / 4))
        }
        return try #require(canvas.makeImage())
    }

    private func png(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        try #require(CGImageDestinationFinalize(dest))
        return bytes as Data
    }

    @Test(arguments: [false, true]) func transparentText(light: Bool) throws {
        let palette = try LogoPalette.sample(image(foreground: CGColor(gray: light ? 1 : 0, alpha: 1)))
        #expect(palette.transparentFraction > 0.6)
        #expect(!palette.hasWhiteBackground)
        #expect(palette.contentBounds.width < 0.7 && palette.contentBounds.width > 0.4)
        let foreground = try #require(palette.dominant)
        for dark in [false, true] {
            for high in [false, true] {
                let color = try #require(palette.backdrop(dark: dark, increasedContrast: high).color)
                #expect((color.luminance < 0.5) == light)
                #expect(foreground.contrast(with: color) >= (high ? 7 : 4.5))
            }
        }
    }

    @Test func opaqueWhiteColorAndEmpty() throws {
        let red = CGColor(red: 0.95, green: 0.1, blue: 0.2, alpha: 1)
        let white = try LogoPalette.sample(image(base: 1, foreground: red))
        let colorful = try LogoPalette.sample(image(foreground: red))
        let empty = try LogoPalette.sample(image())
        #expect(white.hasWhiteBackground && white.transparentFraction == 0)
        #expect(try #require(white.dominant).green < 0.3)
        #expect(empty == .empty)
        let foreground = try #require(colorful.dominant)
        #expect(foreground.red > 0.85 && foreground.blue < 0.4)
        for dark in [false, true] {
            for high in [false, true] {
                #expect(empty.backdrop(dark: dark, increasedContrast: high) == .secondary)
                guard case let .neutral(color) = white.backdrop(dark: dark, increasedContrast: high) else {
                    Issue.record("Opaque mark requires a neutral backdrop")
                    continue
                }
                #expect(color.red == color.green && color.luminance > 0.65)
                let backdrop = try #require(colorful.backdrop(dark: dark, increasedContrast: high).color)
                #expect(foreground.contrast(with: backdrop) >= 4.5)
            }
        }
    }

    @Test func boundedAndSeparatedCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let feed = try ArtworkFeed(png(image(width: 2048, height: 512, base: 1,
                                           foreground: CGColor(gray: 0, alpha: 1))))
        let provider = PlaylistArtworkProvider(directory: dir) { _ in await feed.fetch() }
        let url = try #require(URL(string: "https://image.example.invalid/art?q=fixture"))
        let instance = UUID()
        func fetch(_ id: UUID, _ size: Int, _ revision: String = "a", _ scope: String = "local") async throws -> PlaylistArtwork {
            try await provider.artwork(url: url, instanceID: id, revision: revision, scope: scope, pixels: size)
        }
        let first = try await fetch(instance, 120)
        #expect(first.image.width == 128 && first.image.height == 32)
        let fromMemory = try await fetch(instance, 125)
        #expect(fromMemory.palette == first.palette)
        #expect(await feed.count == 1)
        await provider.clearMemory()
        let fromDisk = try await fetch(instance, 128)
        #expect(fromDisk.image.width == 128)
        #expect(await feed.count == 1)
        _ = try await fetch(UUID(), 128)
        _ = try await fetch(instance, 128, "b")
        _ = try await fetch(instance, 128, "a", "different")
        let largest = try await fetch(instance, .max)
        #expect(largest.image.width == 960)
        #expect(await feed.count == 5)
        let bridge = provider.cacheBridge
        #expect(try await bridge.measure() > 0)
        try await bridge.clear()
        #expect(try await bridge.measure() == 0)
        _ = try await fetch(instance, 128)
        #expect(await feed.count == 6)
    }

    @Test func rejectsNonNetworkAndOversizedImages() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let provider = PlaylistArtworkProvider(directory: dir) { _ in Data(count: (2 << 20) + 1) }
        await #expect(throws: PlaylistArtworkProvider.Failure.invalidURL) {
            try await provider.artwork(url: URL(fileURLWithPath: "/fixture"), instanceID: UUID(),
                                       revision: "a", scope: "local", pixels: 64)
        }
        let url = try #require(URL(string: "https://images.example.invalid/a"))
        await #expect(throws: PlaylistArtworkProvider.Failure.tooLarge) {
            try await provider.artwork(url: url, instanceID: UUID(), revision: "a", scope: "local", pixels: 64)
        }
    }
}
