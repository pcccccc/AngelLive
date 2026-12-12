import Foundation
import CoreGraphics
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import AngelLiveCore

@Suite struct PlatformAppearanceV2Tests {
    @Test func customColorsNormalizeAndUseLuminance() throws {
        #expect(PlatformBackgroundStyle.customColor(hex: "#3af").normalized == .customColor(hex: "#33AAFF"))
        #expect(PlatformBackgroundStyle.customColor(hex: "347b9e80").normalized == .customColor(hex: "#347B9E"))
        #expect(PlatformBackgroundStyle.customColor(hex: "invalid").normalized == .defaultAsset)
        #expect(try #require(PlatformRGBAColor(hex: "#FFFFFF")).relativeLuminance == 1)
        #expect(try #require(PlatformRGBAColor(hex: "#000000")).relativeLuminance == 0)
        for hex in ["#EAE4DA", "#FFFFFF"] {
            #expect(try !#require(PlatformRGBAColor(hex: hex)).prefersLightForeground())
        }
        let neon = try #require(PlatformRGBAColor(hex: "#00FF00"))
        let top = neon.derivedCardGradient.topLeading
        #expect((top.green - top.red) / top.green <= 0.78)
        #expect(top.red > 0 && top.blue > 0)
    }

    @Test func legacySnapshotWithoutV2KeysDecodes() throws {
        var original = PlatformAppearanceSnapshot()
        original.gridDensity = .compact
        original.orderedPluginIds = ["fixture.alpha"]
        let data = try JSONEncoder().encode(original)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "liveRoomDensities")
        json.removeValue(forKey: "liveRoomDensityUpdatedAt")
        json.removeValue(forKey: "orderResetAt")
        let decoded = try PlatformAppearanceSnapshot.decode(JSONSerialization.data(withJSONObject: json))
        #expect(decoded.gridDensity == .compact)
        #expect(decoded.orderedPluginIds == ["fixture.alpha"])
        #expect(decoded.liveRoomDensities.isEmpty)
        #expect(decoded.liveRoomDensityUpdatedAt.isEmpty)
        #expect(decoded.orderResetAt == nil)
    }

    @Test func densityMergeUsesEachIdiomTimestamp() {
        let old = Date(timeIntervalSince1970: 10)
        let new = Date(timeIntervalSince1970: 20)
        var local = PlatformAppearanceSnapshot()
        local.gridDensity = .compact
        local.globalUpdatedAt = new
        local.liveRoomDensities = [.phone: .compact, .pad: .comfortable, .mac: .compact]
        local.liveRoomDensityUpdatedAt = [.phone: new, .pad: old, .mac: new]
        var remote = PlatformAppearanceSnapshot()
        remote.liveRoomDensities = [.phone: .comfortable, .pad: .compact, .mac: .comfortable]
        remote.liveRoomDensityUpdatedAt = [.phone: old, .pad: new, .mac: old]
        let merged = PlatformAppearanceSyncMerge.merge(local: local, remote: remote)
        #expect(merged.gridDensity == .compact)
        #expect(merged.liveRoomDensity(for: .phone) == .compact)
        #expect(merged.liveRoomDensity(for: .pad) == .compact)
        #expect(merged.liveRoomDensity(for: .mac) == .compact)
        #expect(merged.liveRoomDensityUpdatedAt[.pad] == new)
    }

    @Test @MainActor func densitiesSurviveReloadResetImportAndUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.updateGlobal(\.gridDensity, to: .comfortable)
        store.updateLiveRoomDensity(.compact, for: .phone)
        store.updateLiveRoomDensity(.comfortable, for: .pad)
        store.updateLiveRoomDensity(.compact, for: .mac)
        try await store.flush()
        let reloaded = PlatformAppearanceStore(directory: directory)
        await reloaded.ready()
        #expect(reloaded.snapshot.gridDensity == .comfortable)
        #expect(reloaded.liveRoomDensity(for: .phone) == .compact)
        #expect(reloaded.liveRoomDensity(for: .pad) == .comfortable)
        #expect(reloaded.liveRoomDensity(for: .mac) == .compact)
        reloaded.resetAll(defaultOrder: ["fixture.alpha"])
        #expect(reloaded.liveRoomDensity(for: .phone) == .compact)
        let archive = try await PlatformAppearanceThemeArchive.exportData(from: reloaded.snapshot, name: "Example")
        let package = try PlatformAppearanceThemeArchive.readPackage(from: archive)
        let encoded = try JSONEncoder().encode(package.manifest.snapshot)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(json["liveRoomDensities"] == nil)
        #expect(json["liveRoomDensityUpdatedAt"] == nil)
        try await reloaded.applyImportedTheme(package, installedPluginIds: ["fixture.alpha"])
        #expect(reloaded.hasPreImportBackup)
        #expect(reloaded.liveRoomDensity(for: .pad) == .comfortable)
        #expect(try await reloaded.restorePreImportBackup())
        #expect(reloaded.liveRoomDensity(for: .mac) == .compact)
        try await reloaded.flush()
    }

    @Test func payloadExcludesPlaylistAndCapsDormantOverrides() {
        let playlist = "playlist:00000000-0000-0000-0000-000000000001"
        var snapshot = PlatformAppearanceSnapshot()
        snapshot.orderedPluginIds = [playlist, "fixture.alpha"]
        snapshot.cardOverrides[playlist] = .init(pluginId: playlist, spansTwoColumns: true)
        snapshot.cardOverrides["fixture.alpha"] = .init(pluginId: "fixture.alpha", spansTwoColumns: true)
        for index in 0..<40 {
            let id = String(format: "fixture.dormant.%02d", index)
            snapshot.cardOverrides[id] = .init(pluginId: id, spansTwoColumns: true)
        }
        let payload = PlatformAppearanceThemePayload(snapshot: snapshot)
        #expect(!payload.orderedPluginIds.contains(playlist))
        #expect(payload.cardOverrides[playlist] == nil)
        let applied = payload.applying(to: .init(), installedPluginIds: ["fixture.alpha"])
        #expect(applied.cardOverrides["fixture.alpha"] != nil)
        #expect(applied.cardOverrides.count == PlatformAppearanceThemeArchive.maxDormantOverrides + 1)
    }

    @Test func importOptionsPreserveOrApplyOrderAndCards() {
        var base = PlatformAppearanceSnapshot()
        base.orderedPluginIds = ["fixture.alpha", "fixture.beta"]
        base.cardOverrides["fixture.alpha"] = .init(pluginId: "fixture.alpha", titleVisibility: .hidden)
        var theme = PlatformAppearanceSnapshot()
        theme.orderedPluginIds = ["fixture.beta", "fixture.alpha"]
        theme.cardOverrides["fixture.alpha"] = .init(pluginId: "fixture.alpha", titleVisibility: .always)
        let payload = PlatformAppearanceThemePayload(snapshot: theme)
        for keepOrder in [true, false] {
            for applyCards in [true, false] {
                let result = payload.applying(to: base, installedPluginIds: ["fixture.alpha", "fixture.beta"],
                                              keepCurrentOrder: keepOrder, applyCardOverrides: applyCards)
                #expect(result.orderedPluginIds == (keepOrder ? base.orderedPluginIds : theme.orderedPluginIds))
                #expect(result.cardOverrides["fixture.alpha"]?.titleVisibility == (applyCards ? .always : .hidden))
            }
        }
    }

    @Test func oversizedArchiveIsRejectedWithStructuredError() {
        let bytes = Data(repeating: 0, count: 10_000_001)
        #expect(throws: PlatformAppearanceThemeError.fileTooLarge) {
            try PlatformAppearanceThemeArchive.readPackage(from: bytes)
        }
    }

    #if !os(tvOS)
    @Test @MainActor func customCardTitleAndHairlinePixels() throws {
        let size = CGSize(width: 160, height: 120)
        let fallback = Image(systemName: "square")
        func render<V: View>(_ view: V, scheme: ColorScheme) throws -> [UInt8] {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme).environment(\.displayScale, 2))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == 320 && image.height == 240)
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let success = bytes.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(origin: .zero, size: CGSize(width: image.width, height: image.height)))
                return true
            }
            #expect(success)
            return bytes
        }
        func card(_ hex: String, title: String) -> some View {
            var snapshot = PlatformAppearanceSnapshot()
            snapshot.globalBackground = .customColor(hex: hex)
            return PlatformAppearanceCard(pluginID: "fixture.alpha", title: title, liveType: "fixture.alpha",
                appearance: .init(pluginId: "fixture.alpha", logoMode: .symbol(name: "star", tintHex: "#888888"),
                                  titleVisibility: .always), snapshot: snapshot, idiom: .phone,
                defaultBackground: fallback).frame(width: size.width, height: size.height)
        }
        for (hex, darkInk) in [("#EAE4DA", true), ("#365B51", false)] {
            let withTitle = try render(card(hex, title: "MMMMMMMM"), scheme: .dark)
            let withoutTitle = try render(card(hex, title: ""), scheme: .dark)
            let matching = stride(from: 0, to: withTitle.count, by: 4).filter { index in
                let rgb = withTitle[index..<(index + 3)]
                let changed = zip(rgb, withoutTitle[index..<(index + 3)]).contains { abs(Int($0) - Int($1)) > 20 }
                return changed && (darkInk ? rgb.allSatisfy { $0 < 60 } : rgb.allSatisfy { $0 > 200 })
            }
            #expect(matching.count > 10)
        }
        for (hex, hasBorder) in [("#FFFFFF", true), ("#365B51", false)] {
            let style = PlatformBackgroundStyle.customColor(hex: hex)
            let backdrop = PlatformAppearanceBackdrop(style: style, image: nil, defaultBackground: fallback,
                aura: .init(red: 0.5, green: 0.5, blue: 0.5), size: size, blur: 0, scrim: false)
                .frame(width: size.width, height: size.height)
            let plain = try render(backdrop, scheme: .light)
            let decorated = try render(card(hex, title: ""), scheme: .light)
            let index = 160 * 4
            #expect((Array(plain[index..<(index + 4)]) != Array(decorated[index..<(index + 4)])) == hasBorder)
        }
    }
    #endif

    @Test func rejectsUnsafeArchivePathsAndUnsupportedVersion() throws {
        for path in ["../evil", "/abs", "assets/not-a-sha256", "assets\\evil", "other/file"] {
            #expect(throws: PlatformAppearanceThemeError.unsafeEntryPath) {
                try PlatformAppearanceThemeArchive.readPackage(from: makeZIP([(path, Data())]))
            }
        }
        let manifest = Data("{\"formatVersion\":99}".utf8)
        #expect(throws: PlatformAppearanceThemeError.unsupportedFormatVersion(99)) {
            try PlatformAppearanceThemeArchive.readPackage(from: makeZIP([("manifest.json", manifest)]))
        }
    }

    @Test func rejectsAssetWhoseContentDoesNotMatchIdentifier() throws {
        // The current on-disk contract uses the first 32 lowercase hex digits of SHA-256.
        let id = String(repeating: "a", count: 32)
        var snapshot = PlatformAppearanceSnapshot()
        snapshot.globalBackground = .customImage(assetID: id, focalY: 0.5)
        let manifest = PlatformAppearanceThemeManifest(name: "Example", snapshot: .init(snapshot: snapshot))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let archive = makeZIP([("manifest.json", try encoder.encode(manifest)), ("assets/" + id, Data("tampered".utf8))])
        #expect(throws: PlatformAppearanceThemeError.invalidAsset(id)) {
            try PlatformAppearanceThemeArchive.readPackage(from: archive)
        }
        let fullDigest = String(repeating: "a", count: 64)
        #expect(throws: PlatformAppearanceThemeError.unsafeEntryPath) {
            try PlatformAppearanceThemeArchive.readPackage(from: makeZIP([("assets/" + fullDigest, Data())]))
        }
    }

    @Test @MainActor func undoRestoresConfigurationAndWinsOverImportedCloudState() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PlatformAppearanceAssetCache(directory: directory.appending(path: "assets"))
        let imageID = try await cache.importImage(makeImage(format: .png, red: 0.4), kind: .logo)
        let store = PlatformAppearanceStore(directory: directory)
        await store.ready()
        store.setOrder(["fixture.alpha", "fixture.beta"])
        store.updateGlobal(\.globalBackground, to: .customColor(hex: "#EAE4DA"))
        store.updateCard("fixture.alpha") { $0.logoMode = .customImage(assetID: imageID); $0.titleVisibility = .always }
        try await store.flush()
        let original = store.snapshot
        var theme = PlatformAppearanceSnapshot()
        theme.orderedPluginIds = ["fixture.beta", "fixture.alpha"]
        theme.globalBackground = .customColor(hex: "#365B51")
        theme.cardOverrides["fixture.alpha"] = .init(pluginId: "fixture.alpha", titleVisibility: .hidden)
        theme.cardOverrides["fixture.beta"] = .init(pluginId: "fixture.beta", spansTwoColumns: true)
        let data = try await PlatformAppearanceThemeArchive.exportData(from: theme, name: "Example", assets: cache)
        let package = try PlatformAppearanceThemeArchive.readPackage(from: data)
        try await store.applyImportedTheme(package, installedPluginIds: ["fixture.alpha", "fixture.beta"],
                                           keepCurrentOrder: false, assets: cache)
        let cloud = store.snapshot
        #expect(store.hasPreImportBackup)
        #expect(!cloud.referencedAssetIDs.contains(imageID))
        #expect(try await store.retainedAssetIDs().contains(imageID))
        #expect(try await store.restorePreImportBackup())
        #expect(!store.hasPreImportBackup)
        #expect(try await store.retainedAssetIDs().contains(imageID))
        let restored = store.snapshot
        let merged = PlatformAppearanceSyncMerge.merge(local: restored, remote: cloud)
        for actual in [restored, merged] {
            #expect(actual.orderedPluginIds == original.orderedPluginIds)
            #expect(actual.globalBackground == original.globalBackground)
            #expect(actual.cardOverrides.keys.sorted() == original.cardOverrides.keys.sorted())
            #expect(actual.cardOverrides["fixture.alpha"]?.logoMode == original.cardOverrides["fixture.alpha"]?.logoMode)
            #expect(actual.cardOverrides["fixture.alpha"]?.titleVisibility == .always)
            #expect(actual.cardOverrides["fixture.alpha"]?.backgroundOverride == original.cardOverrides["fixture.alpha"]?.backgroundOverride)
            #expect(actual.cardOverrides["fixture.alpha"]?.spansTwoColumns == original.cardOverrides["fixture.alpha"]?.spansTwoColumns)
        }
    }

    @Test func exportedAssetsRemoveMetadataAndPlaylistOnlyImages() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = PlatformAppearanceAssetCache(directory: directory)
        let jpeg = try makeImage(format: .jpeg, red: 0.2, metadata: true)
        let png = try makeImage(format: .png, red: 0.5, metadata: true)
        let jpegSource = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let jpegProperties = try #require(CGImageSourceCopyPropertiesAtIndex(jpegSource, 0, nil) as? [CFString: Any])
        #expect(jpegProperties[kCGImagePropertyExifDictionary] != nil)
        #expect(jpegProperties[kCGImagePropertyGPSDictionary] != nil)
        #expect(png.range(of: Data("tEXt".utf8)) != nil)
        #expect(PlatformAppearanceAssetCache.containsSensitiveImageMetadata(jpeg))
        #expect(PlatformAppearanceAssetCache.containsSensitiveImageMetadata(png))
        let jpegID = try await cache.importImage(jpeg, kind: .background)
        let pngID = try await cache.importImage(png, kind: .logo)
        let privateID = try await cache.importImage(makeImage(format: .png, red: 0.9), kind: .logo)
        #expect(Set([jpegID, pngID, privateID]).count == 3)
        let playlist = "playlist:00000000-0000-0000-0000-000000000001"
        var snapshot = PlatformAppearanceSnapshot()
        snapshot.globalBackground = .customImage(assetID: jpegID, focalY: 0.5)
        snapshot.orderedPluginIds = ["fixture.alpha", playlist]
        snapshot.cardOverrides["fixture.alpha"] = .init(pluginId: "fixture.alpha", logoMode: .customImage(assetID: pngID))
        snapshot.cardOverrides[playlist] = .init(pluginId: playlist, logoMode: .customImage(assetID: privateID))
        let data = try await PlatformAppearanceThemeArchive.exportData(from: snapshot, name: "Example", assets: cache)
        let package = try PlatformAppearanceThemeArchive.readPackage(from: data)
        #expect(package.assets.count == 2)
        #expect(package.assets[privateID] == nil)
        #expect(!package.manifest.snapshot.orderedPluginIds.contains(playlist))
        #expect(package.manifest.snapshot.cardOverrides[playlist] == nil)
        #expect(package.assets.values.contains { $0.starts(with: [0xff, 0xd8]) })
        #expect(package.assets.values.contains { $0.starts(with: [0x89, 0x50, 0x4e, 0x47]) })
        for image in package.assets.values {
            #expect(!PlatformAppearanceAssetCache.containsSensitiveImageMetadata(image))
        }
    }
}

private func makeImage(format: UTType, red: CGFloat, metadata: Bool = false) throws -> Data {
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: red, green: 0.3, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, format.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = metadata && format == .jpeg ? [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.0, kCGImagePropertyGPSLatitudeRef: "N"]
    ] : [:]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    var data = output as Data
    if metadata && format == .png {
        var chunk = Data("tEXt".utf8)
        chunk.append(Data("Comment\0Example".utf8))
        var insertion = Data()
        insertion.appendBigEndian(UInt32(chunk.count - 4))
        insertion.append(chunk)
        insertion.appendBigEndian(crc32Fixture(chunk))
        data.insert(contentsOf: insertion, at: data.count - 12)
    }
    return data
}

private func crc32Fixture(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffffffff
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
    }
    return crc ^ 0xffffffff
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var number = value.littleEndian
        Swift.withUnsafeBytes(of: &number) { append(contentsOf: $0) }
    }
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        var number = value.bigEndian
        Swift.withUnsafeBytes(of: &number) { append(contentsOf: $0) }
    }
}

private func makeZIP(_ entries: [(String, Data)]) -> Data {
    var body = Data()
    var directory = Data()
    for (path, data) in entries {
        let name = Data(path.utf8)
        let offset = UInt32(body.count)
        var header = Data()
        header.appendLittleEndian(UInt16(20))
        header.appendLittleEndian(UInt16(0x800))
        header.appendLittleEndian(UInt16(0))
        header.appendLittleEndian(UInt16(0))
        header.appendLittleEndian(UInt16(0x21))
        header.appendLittleEndian(crc32Fixture(data))
        header.appendLittleEndian(UInt32(data.count))
        header.appendLittleEndian(UInt32(data.count))
        header.appendLittleEndian(UInt16(name.count))
        header.appendLittleEndian(UInt16(0))
        body.appendLittleEndian(UInt32(0x04034b50))
        body.append(header)
        body.append(name)
        body.append(data)
        directory.appendLittleEndian(UInt32(0x02014b50))
        directory.appendLittleEndian(UInt16(20))
        directory.append(header)
        directory.append(Data(count: 10))
        directory.appendLittleEndian(offset)
        directory.append(name)
    }
    let offset = UInt32(body.count)
    body.append(directory)
    body.appendLittleEndian(UInt32(0x06054b50))
    body.appendLittleEndian(UInt32(0))
    body.appendLittleEndian(UInt16(entries.count))
    body.appendLittleEndian(UInt16(entries.count))
    body.appendLittleEndian(UInt32(directory.count))
    body.appendLittleEndian(offset)
    body.appendLittleEndian(UInt16(0))
    return body
}
