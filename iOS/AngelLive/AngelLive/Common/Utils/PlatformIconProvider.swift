//
//  PlatformIconProvider.swift
//  AngelLive
//
//  统一解析平台图标：只读取沙盒已安装插件 assets，不读取 LiveParse 内置资源。
//

import UIKit
import ImageIO
import AngelLiveCore

enum PlatformIconProvider {
    private static let installedCardIconPrefix = "assets/tv_"
    nonisolated private static let installedTabIconPrefix = "assets/live_card_"
    nonisolated private static let installedListIconPrefix = "assets/pad_live_card_"

    /// 内存缓存：避免滚动时反复进行磁盘 I/O
    private static var tabImageCache: [String: UIImage] = [:]
    private static var cardImageCache: [String: UIImage] = [:]
    private static var listImageCache: [String: UIImage] = [:]

    /// 清除缓存（插件更新后调用）
    static func clearCache() {
        tabImageCache.removeAll()
        cardImageCache.removeAll()
        listImageCache.removeAll()
    }

    /// 播放列表平台：用户设置的图标（已缓存到本地时）。缓存键含文件路径，图标变更后自动失效。
    static func playlistIcon(for liveType: LiveType) -> UIImage? {
        guard let instance = PlaylistInstanceStore.shared.instance(for: liveType),
              let fileURL = PlaylistIconCache.cachedFileURL(for: instance) else {
            return nil
        }
        let cacheKey = "playlist|\(fileURL.path)"
        if let cached = listImageCache[cacheKey] {
            return cached
        }
        let image = UIImage(contentsOfFile: fileURL.path)
        if let image {
            listImageCache[cacheKey] = image
        }
        return image
    }

    static func tabImage(for liveType: LiveType) -> UIImage? {
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return playlistIcon(for: liveType).map(normalizedTabImage)
        }
        let cacheKey = liveType.rawValue
        if let cached = tabImageCache[cacheKey] {
            return cached
        }

        guard let platform = SandboxPluginCatalog.platform(for: liveType) else {
            return nil
        }
        let pluginId = platform.pluginId

        if let installedImage = loadInstalledIcon(pluginId: pluginId, fileName: installedTabIconPrefix + pluginId) {
            let normalizedImage = normalizedTabImage(installedImage)
            tabImageCache[cacheKey] = normalizedImage
            return normalizedImage
        }

        let legacyImage = UIImage(named: installedTabIconPrefix.replacingOccurrences(of: "assets/", with: "") + pluginId)
        if let legacyImage {
            let normalizedImage = normalizedTabImage(legacyImage)
            tabImageCache[cacheKey] = normalizedImage
            return normalizedImage
        }
        return nil
    }

    static func configCardImage(for liveType: LiveType, isDarkMode: Bool) -> UIImage? {
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return playlistIcon(for: liveType)
        }
        let cacheKey = "\(liveType.rawValue)_\(isDarkMode)"
        if let cached = cardImageCache[cacheKey] {
            return cached
        }

        guard let platform = SandboxPluginCatalog.platform(for: liveType) else {
            return nil
        }
        let pluginId = platform.pluginId
        let primaryName = installedCardIconPrefix + pluginId + (isDarkMode ? "_big_dark" : "_big")
        let fallbackName = installedCardIconPrefix + pluginId + (isDarkMode ? "_big" : "_big_dark")

        if let installedImage = loadInstalledIcon(pluginId: pluginId, fileName: primaryName)
            ?? loadInstalledIcon(pluginId: pluginId, fileName: fallbackName) {
            cardImageCache[cacheKey] = installedImage
            return installedImage
        }

        let legacyImage = UIImage(named: primaryName.replacingOccurrences(of: "assets/", with: ""))
        if let legacyImage {
            cardImageCache[cacheKey] = legacyImage
        }
        return legacyImage
    }

    static func pluginManagementImage(for liveType: LiveType) -> UIImage? {
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return playlistIcon(for: liveType)
        }
        let cacheKey = liveType.rawValue
        if let cached = listImageCache[cacheKey] {
            return cached
        }

        guard let platform = SandboxPluginCatalog.platform(for: liveType) else {
            return nil
        }
        let pluginId = platform.pluginId

        if let installedImage = loadInstalledIcon(pluginId: pluginId, fileName: installedListIconPrefix + pluginId) {
            listImageCache[cacheKey] = installedImage
            return installedImage
        }

        let legacyImage = UIImage(named: installedListIconPrefix.replacingOccurrences(of: "assets/", with: "") + pluginId)
        if let legacyImage {
            listImageCache[cacheKey] = legacyImage
        }
        return legacyImage
    }

    /// 管理页独立选图，不读取或写入账号页共用的列表图标缓存。
    static func pluginManagementImage(
        pluginID: String, targetSide: CGFloat, displayScale: CGFloat
    ) async -> UIImage? {
        let icon = await managementIcon(pluginID: pluginID, targetPixels: targetSide * displayScale)
        guard !Task.isCancelled else { return nil }
        switch icon {
        case .bitmap(let bitmap): return UIImage(cgImage: bitmap)
        case .playlist(let liveType): return playlistIcon(for: liveType)
        case .asset(let name): return UIImage(named: name)
        case .unavailable: return nil
        }
    }

    nonisolated private enum ManagementIcon: Sendable {
        case bitmap(CGImage)
        case playlist(LiveType)
        case asset(String)
        case unavailable
    }

    @concurrent
    nonisolated private static func managementIcon(pluginID: String, targetPixels: CGFloat) async -> ManagementIcon {
        guard let liveType = LiveParseJSPlatformManager.platform(forPluginId: pluginID)?.liveType else { return .unavailable }
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return .playlist(liveType)
        }
        guard let platform = SandboxPluginCatalog.platform(for: liveType) else { return .unavailable }
        let pluginId = platform.pluginId
        let fileNames = [installedListIconPrefix, installedTabIconPrefix, "assets/mini_live_card_"]
            .map { $0 + pluginId }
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
            if let best = smallestCovering ?? largest {
                return .bitmap(best)
            }
        }
        return .asset(installedListIconPrefix.replacingOccurrences(of: "assets/", with: "") + pluginId)
    }

    private static func loadInstalledIcon(pluginId: String, fileName: String) -> UIImage? {
        let storage = LiveParsePlugins.shared.storage
        let versionDirs = storage.listInstalledVersions(pluginId: pluginId)
            .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }

        for versionDir in versionDirs {
            let iconURL = versionDir
                .appendingPathComponent(fileName)
                .appendingPathExtension("png")

            if FileManager.default.fileExists(atPath: iconURL.path),
               let image = UIImage(contentsOfFile: iconURL.path) {
                return image
            }
        }

        return nil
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
