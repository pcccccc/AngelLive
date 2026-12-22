import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import AngelLiveCore

extension PlatformAppearanceTests {
    @Test func kubaiPresetIDsResolveToTheirIcons() {
        let presets = PlatformAppearanceOptions.kubaiSymbols
        #expect(presets.map(\.id) == [
            "kubai:tv", "kubai:trophy", "kubai:film", "kubai:gamepad", "kubai:music", "kubai:radio",
            "kubai:flame", "kubai:compass", "kubai:globe", "kubai:book-open", "kubai:sparkles", "kubai:layers"
        ])
        for preset in presets {
            #expect(PlatformAppearanceOptions.kubaiIconName(from: preset.id) == preset.icon)
        }
        #expect(PlatformAppearanceOptions.kubaiIconName(from: "tv") == nil)
        #expect(PlatformAppearanceOptions.kubaiIconName(from: "kubai:unknown-fixture") == nil)
    }

    @Test func kubaiLogoPreservesSymbolAndTintThroughNormalizationAndCoding() throws {
        let logo = PlatformLogoMode.symbol(name: "kubai:tv", tintHex: "#C85A3B")
        #expect(logo.normalized == logo)
        let data = try JSONEncoder().encode(logo.normalized)
        #expect(try JSONDecoder().decode(PlatformLogoMode.self, from: data) == logo)
    }

    #if !os(tvOS)
    @Test @MainActor func sidebarNativeImagesPreserveColorAcrossAppearanceRequests() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        let storage = try LiveParsePluginStorage(baseDirectory: directory.appending(path: "plugins"))
        let icons = PlatformAppearanceSidebarIcons(library: .init(
            store: store, artwork: PlatformAppearanceArtworkLoader(storage: storage),
            assets: PlatformAppearanceAssetCache(directory: directory.appending(path: "assets"))
        ))
        let platform = Platformdescription(title: "Example", pluginId: "fixture.alpha", bigPic: "", smallPic: "",
                                           descripiton: "", liveType: "fixture.alpha")
        await store.ready()

        #if os(macOS)
        typealias NativeImage = NSImage
        #else
        typealias NativeImage = UIImage
        #endif
        func nativeImage() throws -> NativeImage {
            #if os(macOS)
            let image = icons.platformNSImage(for: platform, side: 24, displayScale: 2)
            #expect(!image.isTemplate)
            #expect(image.size == CGSize(width: 24, height: 24))
            #else
            let image = try #require(icons.platformUIImage(for: platform, side: 24, displayScale: 2))
            #expect(image.renderingMode == .alwaysOriginal)
            #endif
            return image
        }

        func pixels(_ image: NativeImage) throws -> Data {
            #if os(macOS)
            let rendered = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let rendered = image.cgImage
            #endif
            guard let bitmap = rendered else { throw CocoaError(.fileReadCorruptFile) }
            #expect(bitmap.width == 48 && bitmap.height == 48)
            return try #require(bitmap.dataProvider?.data) as Data
        }

        func reference(_ scheme: ColorScheme) throws -> Data {
            let original = PlatformAppearanceIcon(
                pluginID: platform.pluginId, title: platform.title, mode: .auto, customImage: nil,
                square: nil, side: 24, radius: 24 * 0.24, isAnimated: false
            )
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: original)
            renderer.scale = 2
            #if os(macOS)
            return try pixels(#require(renderer.nsImage))
            #else
            return try pixels(#require(renderer.uiImage))
            #endif
        }

        func matches(_ lhs: Data, _ rhs: Data, maxChannelDelta: Int = 2) -> Bool {
            guard lhs.count == rhs.count else { return false }
            return zip(lhs, rhs).allSatisfy { abs(Int($0) - Int($1)) <= maxChannelDelta }
        }

        let lightRequest = icons.request(platforms: [platform], catalogRevision: 0, dark: false)
        let lightFallback = try nativeImage()
        #expect(try nativeImage() === lightFallback)
        await icons.load(lightRequest, side: 24, displayScale: 2)
        #expect(try nativeImage() !== lightFallback)
        let lightLoaded = try pixels(nativeImage())
        #expect(try matches(lightLoaded, reference(.light)))
        #expect(try pixels(nativeImage()) == lightLoaded)

        let darkRequest = icons.request(platforms: [platform], catalogRevision: 0, dark: true)
        let darkFallback = try nativeImage()
        #expect(darkFallback !== lightFallback)
        #expect(try nativeImage() === darkFallback)
        await icons.load(darkRequest, side: 24, displayScale: 2)
        #expect(try nativeImage() !== darkFallback)
        let darkLoaded = try pixels(nativeImage())
        #expect(try matches(darkLoaded, reference(.dark)))
        #expect(!matches(darkLoaded, lightLoaded, maxChannelDelta: 20))
        await icons.load(lightRequest, side: 24, displayScale: 2)
        #expect(try pixels(nativeImage()) == darkLoaded)
        try await store.flush()
    }

    @Test @MainActor func cardBorderRendersOnlyForApplicableLightBackgrounds() throws {
        let defaultImage = try makeBitmap(size: 4) { context in
            context.setFillColor(CGColor(gray: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let background = Image(decorative: defaultImage, scale: 1)
        let size = CGSize(width: 120, height: 80)

        func edgePixel<V: View>(_ view: V) throws -> [UInt8] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light)
                .environment(\.displayScale, 1))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == 120 && image.height == 80)
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let rendered = pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(origin: .zero, size: size))
                return true
            }
            #expect(rendered)
            return Array(pixels[(60 * 4)..<(61 * 4)])
        }

        for style in [PlatformBackgroundStyle.defaultAsset, .preset(.ocean), .systemSurface] {
            var snapshot = PlatformAppearanceSnapshot()
            snapshot.globalBackground = style
            let backdrop = PlatformAppearanceBackdrop(style: style, image: nil, defaultBackground: background,
                aura: .init(red: 0.5, green: 0.5, blue: 0.5), size: size, blur: 0, scrim: false)
                .frame(width: size.width, height: size.height)
            let card = PlatformAppearanceCard(pluginID: "fixture.alpha", title: "Example", liveType: "fixture.alpha",
                appearance: .init(pluginId: "fixture.alpha"), snapshot: snapshot, idiom: .phone,
                defaultBackground: background).frame(width: size.width, height: size.height)
            let backdropPixel = try edgePixel(backdrop)
            let cardPixel = try edgePixel(card)
            if style == .systemSurface {
                #expect(cardPixel != backdropPixel)
            } else {
                #expect(cardPixel == backdropPixel)
            }
        }
    }

    @Test @MainActor func sidebarRendersDistinctKubaiGlyphsOnTheSameBadge() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        let storage = try LiveParsePluginStorage(baseDirectory: directory.appending(path: "plugins"))
        let icons = PlatformAppearanceSidebarIcons(library: .init(
            store: store, artwork: PlatformAppearanceArtworkLoader(storage: storage),
            assets: PlatformAppearanceAssetCache(directory: directory.appending(path: "assets"))
        ))
        let platform = Platformdescription(title: "示例", pluginId: "fixture.plugin", bigPic: "", smallPic: "",
                                           descripiton: "", liveType: "fixture.plugin")
        await store.ready()

        func pixels(for symbol: String) async throws -> Data {
            store.updateCard(platform.pluginId) { $0.logoMode = .symbol(name: symbol, tintHex: "#C85A3B") }
            let request = icons.request(platforms: [platform], catalogRevision: 0, dark: false)
            await icons.load(request, side: 24, displayScale: 2)
            let image = icons.image(for: platform, side: 24, displayScale: 2)
            let renderer = ImageRenderer(content: image)
            renderer.scale = 2
            let bitmap = try #require(renderer.cgImage)
            #expect(bitmap.width == 48 && bitmap.height == 48)
            return try #require(bitmap.dataProvider?.data) as Data
        }

        let television = try await pixels(for: "kubai:tv")
        let film = try await pixels(for: "kubai:film")
        #expect(television != film)
        try await store.flush()
    }
    #endif

    @Test func dominantColorIgnoresNeutralAndNearlyTransparentPixels() throws {
        let bitmap = try makeBitmap(size: 32) { context in
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
            context.setFillColor(CGColor(srgbRed: 0.1, green: 1, blue: 0.1, alpha: 0.08))
            context.fill(CGRect(x: 0, y: 24, width: 32, height: 5))
            context.setFillColor(CGColor(srgbRed: 0.92, green: 0.1, blue: 0.15, alpha: 1))
            context.fill(CGRect(x: 0, y: 29, width: 32, height: 3))
        }
        let color = try #require(PlatformIconDominantColor.extract(from: bitmap, cacheKey: "fixture.alpha"))
        #expect(color.red > 0.8 && color.green < 0.2 && color.blue < 0.2)

        let transparent = try makeBitmap(size: 32) { context in
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 1, alpha: 0.07))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        #expect(PlatformIconDominantColor.extract(from: transparent) == nil)
    }

    #if DEBUG
    @Test func inspectionFixturesResolveThroughTheInstalledCatalog() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try PlatformAppearanceDemo.makeManager(in: directory)
        let loader = PlatformAppearanceArtworkLoader(storage: manager.storage)
        let metadata = SandboxPluginCatalog.installedPluginMap(storage: manager.storage)
        let initial = PlatformAppearanceDemo.initialSnapshot
        #expect(initial.globalBackground == .systemSurface)
        #expect(initial.cardOverrides.isEmpty)
        #expect(Set(metadata.keys) == ["fixture.wordmark", "fixture.aura", "fixture.alpha", "fixture.beta"])
        for item in PlatformAppearanceDemo.platforms where !PlaylistPlatformIdentity.isPlaylist(item.liveType) {
            let manifest = try manager.resolve(pluginId: item.pluginId).manifest
            #expect(manifest.displayName == item.title)
            #expect(manifest.platformDescription == item.descripiton)
            let assets = manager.storage.pluginVersionDirectory(pluginId: item.pluginId, version: manifest.version)
                .appending(path: "assets")
            let files = try FileManager.default.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)
            switch item.pluginId {
            case "fixture.wordmark": #expect(files.count == 2)
            case "fixture.aura": #expect(files.count == 1)
            default: #expect(files.isEmpty)
            }
            for file in files {
                let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
                let bitmap = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                if item.pluginId == "fixture.wordmark" {
                    #expect(bitmap.width >= 3 * bitmap.height)
                } else {
                    #expect(bitmap.width == bitmap.height)
                    let color = try #require(PlatformIconDominantColor.extract(from: bitmap))
                    #expect(color.red > color.green && color.green > color.blue)
                }
            }
        }
        let platforms = PlatformAppearanceDemo.platforms.map { ($0.pluginId, $0.liveType) }
        #expect(platforms.filter { PlaylistPlatformIdentity.isPlaylist($0.1) }.count == 1)
        for (id, type) in platforms {
            for dark in [false, true] {
                let artwork = await loader.artwork(
                    pluginID: id,
                    liveType: type,
                    dark: dark,
                    revision: 0,
                    includesWordmark: true
                )
                #expect((artwork.wordmark != nil) == (id == "fixture.wordmark"))
                #expect((artwork.square != nil) == (id == "fixture.aura"))
                #expect((artwork.dominantColor != nil) == (id == "fixture.aura"))
            }
        }
    }
    #endif

    @Test(arguments: [false, true])
    func smallWordmarkFollowsAppearanceAndCatalogRevision(dark: Bool) async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = try LiveParsePluginStorage(baseDirectory: directory)
        let loader = PlatformAppearanceArtworkLoader(storage: storage)
        let id = "fixture.wordmark"
        let assets = storage.pluginVersionDirectory(pluginId: id, version: "1.0.0").appending(path: "assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        let lightURL = assets.appending(path: "tv_\(id)_small.png")
        let darkURL = assets.appending(path: "tv_\(id)_small_dark.png")
        try makePNG(size: 96).write(to: dark ? lightURL : darkURL)

        func load(revision: UInt, includesWordmark: Bool = true) async -> PlatformAppearanceArtwork {
            await loader.artwork(pluginID: id, liveType: "fixture.wordmark", dark: dark,
                                 revision: revision, includesWordmark: includesWordmark)
        }
        #expect(await load(revision: 0).smallWordmark?.width == 96)
        try makePNG(size: 900).write(to: dark ? darkURL : lightURL)
        #expect(await load(revision: 0).smallWordmark?.width == 96)
        #expect(await load(revision: 1).smallWordmark?.width == 768)
        #expect(await load(revision: 1, includesWordmark: false).smallWordmark == nil)
        let playlist = await loader.artwork(pluginID: id, liveType: PlaylistPlatformIdentity.liveType(for: UUID()),
                                            dark: dark, revision: 1, includesWordmark: true)
        #expect(playlist.smallWordmark == nil)
    }

    @Test func smallWordmarkTrimsTransparentCanvasWithSafetyMargin() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = try LiveParsePluginStorage(baseDirectory: directory)
        let id = "fixture.wordmark"
        let assets = storage.pluginVersionDirectory(pluginId: id, version: "1.0.0").appending(path: "assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)

        let canvas = try #require(CGContext(data: nil, width: 320, height: 192, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.clear(CGRect(x: 0, y: 0, width: 320, height: 192))
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        // 位图上下文以左下角为原点，字标距画布上缘 40 像素。
        canvas.fill(CGRect(x: 35, y: 192 - 40 - 22, width: 68, height: 22))
        let image = try #require(canvas.makeImage())
        try pngData(for: image).write(to: assets.appending(path: "tv_\(id)_small.png"))

        let loader = PlatformAppearanceArtworkLoader(storage: storage)
        let artwork = await loader.artwork(pluginID: id, liveType: "fixture.wordmark", dark: false,
                                           revision: 0, includesWordmark: true)
        let mark = try #require(artwork.smallWordmark)
        #expect(mark.width == 72 && mark.height == 26)
        // 上下坐标反转也能裁出相同大小的空白图，继续核实可见字标。
        let ink = PlatformAppearanceArtworkLoader.trimTransparentPadding(mark, margin: 0)
        #expect(ink.width == 68 && ink.height == 22)
    }

    @Test func transparentAndEdgeAlignedWordmarksKeepValidBounds() throws {
        let transparent = try makeBitmap(size: 32) { $0.clear(CGRect(x: 0, y: 0, width: 32, height: 32)) }
        let emptyResult = PlatformAppearanceArtworkLoader.trimTransparentPadding(transparent)
        #expect(emptyResult.width == 32 && emptyResult.height == 32)

        let edge = try makeBitmap(size: 32) { context in
            context.clear(CGRect(x: 0, y: 0, width: 32, height: 32))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 5, height: 7))
        }
        let trimmed = PlatformAppearanceArtworkLoader.trimTransparentPadding(edge)
        #expect(trimmed.width == 7 && trimmed.height == 9)
        let ink = PlatformAppearanceArtworkLoader.trimTransparentPadding(trimmed, margin: 0)
        #expect(ink.width == 5 && ink.height == 7)
    }

    @Test func highResolutionWordmarkRetainsVisiblePixelsAfterTrimming() throws {
        let context = try #require(CGContext(data: nil, width: 640, height: 384, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 640, height: 384))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 150, y: 120, width: 136, height: 44))
        let image = try #require(context.makeImage())
        let trimmed = PlatformAppearanceArtworkLoader.trimTransparentPadding(image)
        #expect(trimmed.width == 140 && trimmed.height == 48)
        let ink = PlatformAppearanceArtworkLoader.trimTransparentPadding(trimmed, margin: 0)
        #expect(ink.width == 136 && ink.height == 44)
    }

    @Test func imageCacheDownsamplesAndRejectsMismatchedIdentity() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PlatformAppearanceAssetCache(directory: directory)
        let png = try makePNG(size: 900)
        let id = try await cache.importImage(png, kind: .logo)
        let image = try #require(await cache.image(for: id))
        #expect(max(image.width, image.height) <= 512)
        #expect(id.count == 32)
        let encoded = try #require(try await cache.data(for: id))
        #expect(PlatformAppearanceAssetCache.assetID(for: encoded) == id)
        await #expect(throws: PlatformAppearanceAssetCache.AssetError.integrityMismatch) {
            try await cache.storeDownloaded(png, assetID: id)
        }
    }

    private func makeBitmap(size: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context)
        return try #require(context.makeImage())
    }

    func makePNG(size: Int) throws -> Data {
        let image = try makeBitmap(size: size) { context in
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.5, blue: 0.7, alpha: 0.7))
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        return try pngData(for: image)
    }

    private func pngData(for image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
