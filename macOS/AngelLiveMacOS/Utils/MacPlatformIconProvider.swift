//
//  MacPlatformIconProvider.swift
//  AngelLiveMacOS
//
//  macOS 平台图标：直链使用系统符号，播放列表与插件异步读取图片。
//

import AppKit
import ImageIO
import Observation
import AngelLiveCore

enum MacPlatformIconProvider {
    static let directStreamSymbol = "link"

    nonisolated private static let tabIconPrefix = "assets/mini_live_card_"
    nonisolated private static let managementIconPrefixes = [
        "assets/pad_live_card_",
        "assets/live_card_",
        tabIconPrefix
    ]

    // Observe just this icon, so finishing one load doesn't invalidate all rows.
    @MainActor @Observable
    fileprivate final class TabIcon {
        var image: NSImage?
        @ObservationIgnored var load: Task<Void, Never>?

        deinit { load?.cancel() }
    }

    @MainActor private static let tabIcons: NSCache<NSString, TabIcon> = {
        let cache = NSCache<NSString, TabIcon>()
        cache.countLimit = 256
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()

    @MainActor
    static func tabImage(for liveType: LiveType, catalogRevision: UInt, pixelSize: Int) -> NSImage? {
        if DirectStreamPlatformIdentity.isDirectStream(liveType) {
            return NSImage(systemSymbolName: directStreamSymbol, accessibilityDescription: DirectStreamPlatformIdentity.displayName)
        }
        let size = NSSize(width: 16, height: 16)
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return playlistIcon(
                for: PlaylistInstanceStore.shared.instance(for: liveType)?.iconURL,
                catalogRevision: catalogRevision, pixelSize: pixelSize, logicalSize: size
            )
        }
        let key = "tab:\(catalogRevision):\(pixelSize):\(liveType.rawValue)" as NSString
        return cachedIcon(key: key, pixelSize: pixelSize, logicalSize: size, cacheMissing: true) {
            await tabBitmap(for: liveType, pixelSize: pixelSize, revision: catalogRevision)
        }
    }

    @MainActor
    static func playlistIcon(
        for iconURL: String?, catalogRevision: UInt, pixelSize: Int, logicalSize: NSSize = .zero
    ) -> NSImage? {
        guard let iconURL, !iconURL.isEmpty else { return nil }
        let key = "playlist:\(catalogRevision):\(pixelSize):\(logicalSize.width):\(iconURL)" as NSString
        return cachedIcon(key: key, pixelSize: pixelSize, logicalSize: logicalSize, cacheMissing: false) {
            let item = PlaylistInstance(name: "", iconURL: iconURL, sourceURL: "")
            return await RemoteAvatarDataLoader.shared.playlistIcon(
                for: item, pixelSize: pixelSize, revision: catalogRevision
            )
        }
    }

    @MainActor
    private static func cachedIcon(
        key: NSString, pixelSize: Int, logicalSize: NSSize, cacheMissing: Bool,
        load: @escaping @MainActor () async -> CGImage?
    ) -> NSImage? {
        if let cached = tabIcons.object(forKey: key) { return cached.image }

        let icon = TabIcon()
        tabIcons.setObject(icon, forKey: key, cost: pixelSize * pixelSize * 4)
        icon.load = Task { [weak icon] in
            let bitmap = await load()
            guard !Task.isCancelled, let icon, tabIcons.object(forKey: key) === icon else { return }
            if let bitmap {
                icon.image = NSImage(cgImage: bitmap, size: logicalSize)
            } else if !cacheMissing {
                // Playlist sync can publish its instance before the local icon file arrives.
                tabIcons.removeObject(forKey: key)
            }
        }
        return icon.image
    }

    @concurrent
    nonisolated private static func tabBitmap(for liveType: LiveType, pixelSize: Int, revision: UInt) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let installed = resolveInstalledPluginId(for: liveType)
        if let installed, let image = await installedTabBitmap(pluginID: installed, pixelSize: pixelSize, revision: revision) {
            return image
        }
        guard !Task.isCancelled, let fallback = SandboxPluginCatalog.platform(for: liveType)?.pluginId,
              fallback != installed else { return nil }
        return await installedTabBitmap(pluginID: fallback, pixelSize: pixelSize, revision: revision)
    }

    @concurrent
    nonisolated private static func installedTabBitmap(pluginID: String, pixelSize: Int, revision: UInt) async -> CGImage? {
        let versions = LiveParsePlugins.shared.storage.listInstalledVersions(pluginId: pluginID)
            .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }
        for version in versions {
            guard !Task.isCancelled else { return nil }
            let url = version.appendingPathComponent(tabIconPrefix + pluginID).appendingPathExtension("png")
            if let image = await RemoteAvatarDataLoader.shared.localImage(at: url, pixelSize: pixelSize, revision: revision) {
                return image
            }
        }
        return nil
    }

    nonisolated private static func loadManagementBitmap(
        pluginId: String, fileNames: [String], targetPixels: CGFloat
    ) -> CGImage? {
        let versions = LiveParsePlugins.shared.storage.listInstalledVersions(pluginId: pluginId)
            .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        for version in versions {
            var smallestCovering: CGImage?
            var largest: CGImage?
            for fileName in fileNames {
                let url = version.appendingPathComponent(fileName).appendingPathExtension("png")
                guard FileManager.default.fileExists(atPath: url.path),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let bitmap = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions) else { continue }
                let area = Double(bitmap.width) * Double(bitmap.height)
                if largest.map({ area > Double($0.width) * Double($0.height) }) ?? true { largest = bitmap }
                if CGFloat(bitmap.width) >= targetPixels, CGFloat(bitmap.height) >= targetPixels,
                   smallestCovering.map({ area < Double($0.width) * Double($0.height) }) ?? true {
                    smallestCovering = bitmap
                }
            }
            // Keep the first available version; select resolution only among its resources.
            if let best = smallestCovering ?? largest {
                return best
            }
        }
        return nil
    }

    /// 管理页按目标像素选择最小足够资源，不复用侧栏的逻辑尺寸。
    @concurrent
    nonisolated static func pluginManagementBitmap(
        pluginID: String, targetSide: CGFloat, displayScale: CGFloat, catalogRevision: UInt
    ) async -> CGImage? {
        guard !Task.isCancelled, let liveType = LiveParseJSPlatformManager.platform(forPluginId: pluginID)?.liveType else { return nil }
        let targetPixels = targetSide * displayScale
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            guard let playlist = PlaylistInstanceStore.shared.instance(for: liveType) else { return nil }
            return await RemoteAvatarDataLoader.shared.playlistIcon(
                for: playlist, pixelSize: max(1, Int(ceil(targetPixels))), revision: catalogRevision
            )
        }
        if let pluginId = resolveInstalledPluginId(for: liveType),
           let image = loadManagementBitmap(
               pluginId: pluginId,
               fileNames: managementIconPrefixes.map { $0 + pluginId },
               targetPixels: targetPixels
           ) {
            return image
        }

        if let platform = SandboxPluginCatalog.platform(for: liveType) {
            return loadManagementBitmap(
                pluginId: platform.pluginId,
                fileNames: managementIconPrefixes.map { $0 + platform.pluginId },
                targetPixels: targetPixels
            )
        }

        return nil
    }

    nonisolated private static func resolveInstalledPluginId(for liveType: LiveType) -> String? {
        let rawValue = liveType.rawValue

        for (pluginId, metadata) in SandboxPluginCatalog.installedPluginMap() {
            if metadata.liveTypes.contains(rawValue) || metadata.liveTypes.isEmpty && pluginId == rawValue {
                return pluginId
            }
        }

        return nil
    }
}
