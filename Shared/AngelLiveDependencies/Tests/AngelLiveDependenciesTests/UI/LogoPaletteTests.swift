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
            canvas.fillEllipse(in: rect.insetBy(dx: rect.width / 4, dy: rect.height / 4))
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
                let pair = light ? (high ? [0x1E222B, 0x14171E] : [0x272B36, 0x1C2029])
                                 : (high ? [0xF7F8FA, 0xE4E8EF] : [0xF2F4F8, 0xD8DDE6])
                #expect(color == LogoColor(rgb: pair[dark ? 1 : 0]))
                #expect(palette.isAchromatic && palette.edgeOpacity < 0.85)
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
                #expect(color == LogoColor(rgb: dark ? 0x20242E : 0xF3F5F9))
                #expect(white.logoMultiply(dark: dark) == LogoColor(rgb: dark ? 0xDCE0E8 : 0xF3F5F9))
                #expect(colorful.logoMultiply(dark: dark) == LogoColor(rgb: 0xFFFFFF))
                #expect(white.edgeOpacity == 1 && white.edgeDeviation < 0.001)
                #expect(white.backdrop(dark: dark, increasedContrast: high).surfaceLuminance == color.luminance)
                let backdrop = try #require(colorful.backdrop(dark: dark, increasedContrast: high).color)
                #expect(!colorful.isAchromatic && colorful.chromaFraction > 0.8)
                if high { #expect(backdrop == LogoColor(rgb: dark ? 0xE4E8EF : 0xF7F8FA)) }
                else {
                    #expect(abs(backdrop.hsv.brightness - (dark ? 0.85 : 0.96)) < 0.001)
                    #expect(abs(backdrop.hsv.saturation - (dark ? 0.08 : 0.06)) < 0.001)
                }
            }
        }
    }

    @Test func matteWithTransparentPaddingAndTrimThreshold() throws {
        let canvas = try #require(CGContext(data: nil, width: 201, height: 100, bitsPerComponent: 8, bytesPerRow: 804,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(gray: 1, alpha: 0.03)
        canvas.fill(CGRect(x: 0, y: 0, width: 201, height: 100))
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 36, y: 12, width: 120, height: 30))
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.fill(CGRect(x: 72, y: 20, width: 20, height: 10))
        let mark = try PlaylistArtwork(image: #require(canvas.makeImage()))
        #expect(mark.trimmed?.width == 120 && mark.trimmed?.height == 30)
        #expect(mark.palette.trimmedAspectRatio == 4)
        #expect(mark.palette.hasWhiteBackground && mark.palette.edgeOpacity == 1)
        let cropped = try #require(mark.trimmed)
        #expect(LogoPalette.sample(cropped).hasWhiteBackground)
        canvas.setFillColor(gray: 1, alpha: 0.05)
        canvas.fill(CGRect(x: 0, y: 80, width: 1, height: 1))
        let mark2 = try PlaylistArtwork(image: #require(canvas.makeImage()))
        #expect(mark2.trimmed?.width == 156 && mark2.trimmed?.height == 69)
    }

    @Test func midToneAndLuminousInk() throws {
        for light in [false, true] {
            let ink = CGColor(red: light ? 1 : 0.05, green: light ? 0.95 : 0.75, blue: 0.14, alpha: 1)
            let p = try LogoPalette.sample(image(width: 350, height: 80, foreground: ink))
            #expect(!p.isAchromatic && !p.hasWhiteBackground && p.trimmedAspectRatio > 2.60)
            #expect((p.foregroundLuminance > 0.68) == light)
            for dark in [false, true] {
                for high in [false, true] {
                    let value = try #require(p.backdrop(dark: dark, increasedContrast: high).color)
                    let expected = light ? (dark ? 0.18 : 0.24) - (high ? 0.05 : 0)
                                         : (dark ? (high ? 0.13 : 0.18) : (high ? 0.97 : 0.95))
                    #expect(abs(value.hsv.brightness - expected) < 0.001)
                    let dominant = try #require(p.dominant)
                    #expect(abs(value.hsv.hue - dominant.hsv.hue) < 0.001)
                    let s = dominant.hsv.saturation
                    let saturation = light ? min(s * (dark ? 0.30 : 0.42), dark ? 0.24 : 0.36)
                        : min(s * (dark ? 0.22 : 0.10), dark ? 0.20 : 0.10) * (high ? 0.5 : 1)
                    #expect(abs(value.hsv.saturation - saturation) < 0.001)
                }
            }
        }
    }

    @Test func avatarAndNearWhiteMatte() throws {
        let ink = CGColor(red: 0.07, green: 0.65, blue: 0.7, alpha: 1)
        let matte = try PlaylistArtwork(image: image(width: 64, base: 0.97, foreground: ink))
        #expect(matte.palette.blendsLightMatte)
        #expect(matte.palette.usesAvatarMonogram)
        #expect(matte.palette.backdrop(dark: false, increasedContrast: true).color == LogoColor(rgb: 0xF3F5F9))
        let corrected = try #require(matte.lightMatte)
        #expect(try #require(LogoPalette.sample(corrected).matte).luminance > 0.995)
        let white = try PlaylistArtwork(image: image(base: 1, foreground: ink))
        #expect(white.lightMatte == nil)
        let gray = try LogoPalette.sample(image(base: 0.93, foreground: ink))
        #expect(!gray.blendsLightMatte)
        #expect(gray.logoMultiply(dark: false) == LogoColor(rgb: 0xFFFFFF))
        for width in [200, 368, 370, 372, 650] {
            let palette = try LogoPalette.sample(image(width: width * 2, height: 400, foreground: ink))
            #expect(palette.trimmedAspectRatio == Double(width) / 200)
            #expect(palette.usesAvatarMonogram == (width > 370))
        }
        #expect(LogoPalette.empty.usesAvatarMonogram)
    }

    @Test func marksAndGeometry() {
        var indices = Set<Int>()
        for dark in [false, true] {
            for high in [false, true] {
                for (name, text) in [("纪实频道高清 HD", "纪"), ("abcd 4K", "ABCD"), ("sample", "SAMP"), (" ", "?"),
                                     ("新闻频道 6", "新"), ("文艺频道 5", "文"), ("25 - 测试频道_高清", "测"),
                                     ("abc FHD-4K_13", "ABC"), ("ab 综合 频道 6", "AB"), ("xY-超清_1", "XY")] {
                    let mark = PlaylistMonogram(name: name, dark: dark, increasedContrast: high)
                    #expect(mark.text == text)
                    #expect(mark.foreground.contrast(with: mark.surface) >= (high ? 5.5 : 4.5))
                }
                for n in 0..<40 {
                    let mark = PlaylistMonogram(name: String(UnicodeScalar(0x4E00 + n)!), dark: dark, increasedContrast: high)
                    indices.insert(mark.index)
                    #expect(mark.foreground.contrast(with: mark.disc) >= (high ? 5.5 : 4.5))
                }
            }
        }
        #expect(indices == Set(0..<6))
        let box = CGSize(width: 160, height: 90)
        for (aspect, height) in [(1.0, 48.6), (1.35, 45.0), (2.6, 105.6 / 2.6), (4.0, 31.2)] {
            let frame = PlaylistCoverSize.standard.inkFrame(in: box, aspect: aspect, progress: true)
            #expect(abs(frame.height - height) < 0.001)
            #expect(abs(frame.midY - 42) < 0.001)
        }
        for (size, values) in zip(PlaylistCoverSize.allCases, [[8.0, 6, 2.5], [6, 5, 2], [7, 5, 2.5],
                                                               [12, 10, 4], [5, 4, 2], [10, 8, 3.5]]) {
            if size.televisionSize {
                #expect(size.monogramFontSize == (size.switcher ? 40 : 52))
            } else {
                #expect(size.monogramFontSize == (size.switcher ? 20 : 26))
            }
            for (ar, width, height) in [(1.34, 0.60, 0.54), (1.35, 0.66, 0.50), (2.60, 0.66, 0.50), (2.61, 0.78, 0.38)] {
                for bounds in [CGSize(width: 104, height: 58.5), CGSize(width: 60, height: 120), CGSize(width: 360, height: 80)] {
                    let rect = size.inkFrame(in: bounds, aspect: ar, progress: false)
                    #expect(abs(rect.midY - bounds.height / 2) < 0.001)
                    #expect(abs(rect.height - min(bounds.width * width / ar, bounds.height * height)) < 0.001)
                    #expect(abs(rect.width - rect.height * ar) < 0.001)
                }
            }
            let m = size.metrics
            #expect([m.horizontal, m.bottom, m.height] == values.map { CGFloat($0) })
            let frame = size.inkFrame(in: box, aspect: 2, progress: true)
            #expect(abs(frame.midY - (size.televisionSize ? 41 : 42)) < 0.001)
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
