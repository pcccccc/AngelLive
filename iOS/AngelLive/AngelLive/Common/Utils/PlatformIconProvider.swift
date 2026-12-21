//
//  PlatformIconProvider.swift
//  AngelLive
//
//  原生来源使用系统图标或本地缓存，插件仅使用已安装资源。
//

import UIKit
import ImageIO
import AngelLiveCore

enum PlatformIconProvider {
    nonisolated static let directStreamSymbol = "link"
    nonisolated private static let installedTabIconPrefix = "assets/live_card_"
    nonisolated private static let installedListIconPrefix = "assets/pad_live_card_"

    static func cardAppearance(for platform: Platformdescription, in snapshot: PlatformAppearanceSnapshot) -> PlatformCardAppearanceOverride {
        var appearance = snapshot.appearance(for: platform.pluginId)
        if DirectStreamPlatformIdentity.isDirectStream(platform.liveType), appearance.logoMode == .auto {
            appearance.logoMode = .symbol(name: directStreamSymbol, tintHex: nil)
        }
        return appearance
    }

    static func tabImage(for liveType: LiveType, displayScale: CGFloat) async -> UIImage? {
        let icon = await installedIcon(liveType, prefixes: [installedTabIconPrefix], targetPixels: 25 * displayScale)
        return icon.image.map(normalizedTabImage)
    }

    static func accountImage(for liveType: LiveType, displayScale: CGFloat) async -> UIImage? {
        let icon = await installedIcon(liveType, prefixes: [installedListIconPrefix], targetPixels: 24 * displayScale)
        return icon.image
    }

    static func pluginManagementImage(
        pluginID: String, targetSide: CGFloat, displayScale: CGFloat
    ) async -> UIImage? {
        let icon = await managementIcon(pluginID: pluginID, targetPixels: targetSide * displayScale)
        return icon.image
    }

    nonisolated private enum Icon: Sendable {
        case bitmap(CGImage)
        case asset(String)
        case symbol(String)
        case unavailable

        @MainActor var image: UIImage? {
            guard !Task.isCancelled else { return nil }
            switch self {
            case .bitmap(let bitmap): return UIImage(cgImage: bitmap)
            case .asset(let name): return UIImage(named: name)
            case .symbol(let name): return UIImage(systemName: name)
            case .unavailable: return nil
            }
        }
    }

    @concurrent
    nonisolated private static func managementIcon(pluginID: String, targetPixels: CGFloat) async -> Icon {
        guard let liveType = LiveParseJSPlatformManager.platform(forPluginId: pluginID)?.liveType else { return .unavailable }
        return await installedIcon(
            liveType, prefixes: [installedListIconPrefix, installedTabIconPrefix, "assets/mini_live_card_"],
            targetPixels: targetPixels
        )
    }

    @concurrent
    nonisolated private static func installedIcon(
        _ liveType: LiveType, prefixes: [String], targetPixels: CGFloat
    ) async -> Icon {
        guard !Task.isCancelled else { return .unavailable }
        if DirectStreamPlatformIdentity.isDirectStream(liveType) {
            return .symbol(directStreamSymbol)
        }
        let maxPixelSize = Int(targetPixels.rounded(.up))
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            guard let instance = PlaylistInstanceStore.shared.instance(for: liveType),
                  let file = PlaylistIconCache.cachedFileURL(for: instance),
                  let bitmap = await LocalArtworkImageLoader.shared.thumbnail(for: file, maxPixelSize: maxPixelSize)
            else { return .unavailable }
            return .bitmap(bitmap)
        }
        guard let pluginID = SandboxPluginCatalog.platform(for: liveType)?.pluginId else { return .unavailable }
        let versions = LiveParsePlugins.shared.storage.listInstalledVersions(pluginId: pluginID)
            .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }
        for version in versions {
            guard !Task.isCancelled else { return .unavailable }
            let urls = prefixes.map { version.appendingPathComponent($0 + pluginID).appendingPathExtension("png") }
            let candidates = urls.count == 1 ? urls : orderedIcons(urls, targetPixels: targetPixels)
            for url in candidates {
                if let bitmap = await LocalArtworkImageLoader.shared.thumbnail(for: url, maxPixelSize: maxPixelSize) {
                    return .bitmap(bitmap)
                }
            }
        }
        guard let prefix = prefixes.first else { return .unavailable }
        return .asset(prefix.replacingOccurrences(of: "assets/", with: "") + pluginID)
    }

    // Prefer the smallest original that covers the slot, then the largest remaining image.
    // Rank by metadata before decoding so corrupt candidates can still fall through.
    nonisolated private static func orderedIcons(_ urls: [URL], targetPixels: CGFloat) -> [URL] {
        let candidates = urls.compactMap { url -> (url: URL, covers: Bool, area: Double)? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
            return (url, CGFloat(min(width, height)) >= targetPixels, Double(width) * Double(height))
        }
        return candidates.sorted { lhs, rhs in
            if lhs.covers != rhs.covers { return lhs.covers }
            return lhs.covers ? lhs.area < rhs.area : lhs.area > rhs.area
        }.map(\.url)
    }

    private static func normalizedTabImage(_ image: UIImage) -> UIImage {
        guard let cgImage = image.cgImage else { return image }

        let targetPoints: CGFloat = 25
        let pixelWidth = CGFloat(cgImage.width)
        let pixelHeight = CGFloat(cgImage.height)
        let scale = max(pixelWidth, pixelHeight) / targetPoints

        guard scale.isFinite, scale > 0 else { return image }
        return UIImage(cgImage: cgImage, scale: scale, orientation: image.imageOrientation)
    }

}
