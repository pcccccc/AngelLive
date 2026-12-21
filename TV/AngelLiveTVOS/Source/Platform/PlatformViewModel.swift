//
//  PlatformViewModel.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/6/14.
//

import Foundation
import ImageIO
import Observation
import SwiftUI
import UIKit
import AngelLiveDependencies
import AngelLiveCore

@Observable
class PlatformViewModel {
    var platformInfo: [Platformdescription] = []

    init() {}

    // The TV model uses local asset names. Match Core's stable order for unranked platforms.
    func orderedPlatforms(in store: PlatformAppearanceStore) -> [Platformdescription] {
        let ids = store.orderedPluginIds
        guard !ids.isEmpty else { return platformInfo }
        let ranks = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return platformInfo.sorted { ranks[$0.pluginId, default: .max] < ranks[$1.pluginId, default: .max] }
    }

    private func normalizedDescription(_ description: String?, liveType: LiveType) -> String {
        let normalized = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !normalized.isEmpty {
            return normalized
        }
        return LiveParseTools.getLivePlatformDescription(liveType)
    }

    func refreshPlatforms(installedPluginIds: [String]) {
        let platformBaseByType = Dictionary(
            LiveParseTools.getAllSupportPlatform().map { ($0.liveType, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let installedPlatforms = SandboxPluginCatalog.availablePlatforms(installedPluginIds: installedPluginIds)

        var seenPluginIds = Set<String>()
        platformInfo = installedPlatforms.compactMap { platform -> Platformdescription? in
            guard seenPluginIds.insert(platform.pluginId).inserted else { return nil }
            let fallbackTitle = LiveParseTools.getLivePlatformName(platform.liveType)
            let title = platformBaseByType[platform.liveType]?.livePlatformName ?? fallbackTitle
            let description = normalizedDescription(
                platformBaseByType[platform.liveType]?.description,
                liveType: platform.liveType
            )

            return Platformdescription(
                title: title,
                pluginId: platform.pluginId,
                bigPic: "tv_\(platform.pluginId)_big",
                smallPic: "tv_\(platform.pluginId)_small",
                descripiton: description,
                liveType: platform.liveType
            )
        }
    }
}


struct Platformdescription: Identifiable {
    let title: String
    let pluginId: String
    let bigPic: String
    let smallPic: String
    let descripiton: String
    let liveType: LiveType

    // pluginId 已在 refreshPlatforms 里 seenPluginIds 去重，保证唯一
    var id: String { pluginId }
}

enum TVPlatformIconProvider {
    private static let installedTabIconPrefix = "assets/live_card_"
    private static let legacyImageCache = NSCache<NSString, UIImage>()

    // FullUI requests share the same in-flight scan and cache missing artwork until a catalog refresh.
    private final class CachedIcon {
        let image: UIImage?
        init(_ image: UIImage?) { self.image = image }
    }

    private static let icons: NSCache<NSString, CachedIcon> = {
        let cache = NSCache<NSString, CachedIcon>()
        cache.countLimit = 128
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()
    private static var loads: [String: Task<UIImage?, Never>] = [:]

    private static func loadInstalledIcon(
        key: String, revision: UInt, load: @escaping @MainActor () async -> UIImage?
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let key = "\(revision)|\(key)"
        if let cached = icons.object(forKey: key as NSString) { return cached.image }
        if let task = loads[key] { return await task.value }
        let task = Task {
            let image = await load()
            let cost = image?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            icons.setObject(CachedIcon(image), forKey: key as NSString, cost: cost)
            loads[key] = nil
            return image
        }
        loads[key] = task
        return await task.value
    }

    static func loadManagementImage(
        pluginID: String, targetSize: CGSize, displayScale: CGFloat, revision: UInt, remote: LiveParseRemotePluginItem?
    ) async -> UIImage? {
        let names = managementIconNames(pluginID: pluginID, remote: remote)
        let targetPixels = CGSize(width: targetSize.width * displayScale, height: targetSize.height * displayScale)
        let key = "management|\(targetPixels)|\(names)"
        return await loadInstalledIcon(key: key, revision: revision) {
            if let bitmap = await installedBitmap(
                pluginID: pluginID, revision: revision, names: names, targetPixels: targetPixels
            ) {
                return UIImage(cgImage: bitmap)
            }
            return managementAssetImage(names: names, targetPixels: targetPixels)
        }
    }

    /// Shelf background color sampled from the icon. Cached per plugin and catalog revision.
    static func managementShelfColor(pluginID: String, revision: UInt, image: UIImage) -> UIColor? {
        guard let bitmap = image.cgImage,
              let color = PlatformIconDominantColor.extract(from: bitmap, cacheKey: "shelf|\(pluginID)|\(revision)")
        else { return nil }
        return UIColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }

    @concurrent
    nonisolated private static func installedBitmap(
        pluginID: String, revision: UInt, names: [String], targetPixels: CGSize
    ) async -> CGImage? {
        let decodeOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        let directories = await versionIndex.directories(for: pluginID, revision: revision)
        for version in directories {
            guard !Task.isCancelled else { return nil }
            let images = names.compactMap { name -> CGImage? in
                guard let url = managementResourceURL(name: name, version: version),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, decodeOptions)
            }
            if let bitmap = selectManagementImage(images, targetPixels: targetPixels, bitmap: { $0 }) { return bitmap }
        }
        return nil
    }

    private static func managementAssetImage(names: [String], targetPixels: CGSize) -> UIImage? {
        let images = names.compactMap { UIImage(named: $0.replacingOccurrences(of: "assets/", with: "")) }
        return selectManagementImage(images, targetPixels: targetPixels, bitmap: \.cgImage)
    }

    nonisolated private static func managementIconNames(pluginID: String, remote: LiveParseRemotePluginItem?) -> [String] {
        [
            "assets/pad_live_card_" + pluginID, "assets/live_card_" + pluginID,
            "assets/mini_live_card_" + pluginID
        ] + [remote?.tvosIcon].compactMap { $0 }
    }

    nonisolated private static let versionIndex = InstalledVersionIndex()

    // Card, detail and player slots have different pixel requirements but share the same directory listing.
    private actor InstalledVersionIndex {
        private var catalogRevision: UInt?
        private var versions: [String: [URL]] = [:]

        func directories(for pluginID: String, revision: UInt) -> [URL] {
            if catalogRevision != revision {
                versions.removeAll(keepingCapacity: true)
                catalogRevision = revision
            }
            if let cached = versions[pluginID] { return cached }
            let urls = LiveParsePlugins.shared.storage.listInstalledVersions(pluginId: pluginID)
                .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }
            versions[pluginID] = urls
            return urls
        }
    }

    nonisolated private static func managementResourceURL(name: String, version: URL) -> URL? {
        // Resource names remain relative to the installed package.
        guard !name.hasPrefix("/"), !name.split(separator: "/").contains(".."),
              URL(string: name)?.scheme == nil else { return nil }
        let file = version.appendingPathComponent(name)
        return file.pathExtension.isEmpty ? file.appendingPathExtension("png") : file
    }

    nonisolated private static func selectManagementImage<Element>(
        _ images: [Element], targetPixels: CGSize, bitmap: (Element) -> CGImage?
    ) -> Element? {
        var smallestCovering: (element: Element, area: Int)?
        var largest: (element: Element, area: Int)?
        for element in images {
            guard let cgImage = bitmap(element) else { continue }
            let area = cgImage.width * cgImage.height
            if let currentLargest = largest {
                if area >= currentLargest.area {
                    largest = (element, area)
                }
            } else {
                largest = (element, area)
            }
            if CGFloat(cgImage.width) >= targetPixels.width,
               CGFloat(cgImage.height) >= targetPixels.height {
                if let currentSmallest = smallestCovering {
                    if area < currentSmallest.area {
                        smallestCovering = (element, area)
                    }
                } else {
                    smallestCovering = (element, area)
                }
            }
        }
        return smallestCovering?.element ?? largest?.element
    }

    static func loadTabImage(for liveType: LiveType, revision: UInt) async -> UIImage? {
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            guard let bitmap = await playlistBitmap(for: liveType), !Task.isCancelled else { return nil }
            return UIImage(cgImage: bitmap)
        }
        return await loadInstalledIcon(key: "tab|\(liveType.rawValue)", revision: revision) {
            guard let platform = await installedPlatform(for: liveType) else { return nil }
            let name = installedTabIconPrefix + platform.pluginId + ".png"
            if let bitmap = await installedBitmap(
                pluginID: platform.pluginId, revision: revision, names: [name], targetPixels: .zero
            ) {
                return UIImage(cgImage: bitmap)
            }
            return UIImage(named: "live_card_\(platform.pluginId)")
        }
    }

    @concurrent
    private static func installedPlatform(for liveType: LiveType) async -> LiveParseJSPlatform? {
        SandboxPluginCatalog.platform(for: liveType)
    }

    @concurrent
    private static func playlistBitmap(for liveType: LiveType) async -> CGImage? {
        let store = PlaylistInstanceStore.shared
        await store.warmUp()
        guard !Task.isCancelled, let instance = store.instance(for: liveType),
              let url = PlaylistIconCache.cachedFileURL(for: instance) else { return nil }
        // The player drawer displays a 40 pt badge at up to 2x.
        return await LocalArtworkImageLoader.shared.thumbnail(for: url, maxPixelSize: 80)
    }

    /// The legacy sidebar and player still require synchronous images.
    private static func legacyPlaylistIcon(for liveType: LiveType) -> UIImage? {
        guard let instance = PlaylistInstanceStore.shared.instance(for: liveType),
              let fileURL = PlaylistIconCache.cachedFileURL(for: instance) else {
            return nil
        }
        return UIImage(contentsOfFile: fileURL.path)
    }

    /// 获取平台 tab 尺寸图标（用于账号管理等列表）
    static func tabImage(for liveType: LiveType) -> UIImage? {
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return legacyPlaylistIcon(for: liveType)
        }
        guard let platform = SandboxPluginCatalog.platform(for: liveType) else {
            return nil
        }
        let pluginId = platform.pluginId

        if let installedImage = legacyInstalledIcon(
            pluginId: pluginId,
            fileNames: [installedTabIconPrefix + pluginId]
        ) {
            return installedImage
        }

        return UIImage(named: "live_card_\(pluginId)")
    }

    private static func legacyInstalledIcon(pluginId: String, fileNames: [String]) -> UIImage? {
        let storage = LiveParsePlugins.shared.storage
        let versionDirs = storage.listInstalledVersions(pluginId: pluginId)
            .sorted { semverCompare($0.lastPathComponent, $1.lastPathComponent) > 0 }

        for versionDir in versionDirs {
            for fileName in fileNames {
                let cacheKey = "\(pluginId)::\(fileName)" as NSString
                if let cached = legacyImageCache.object(forKey: cacheKey) {
                    return cached
                }

                let iconURL = versionDir
                    .appendingPathComponent(fileName)
                    .appendingPathExtension("png")

                if FileManager.default.fileExists(atPath: iconURL.path),
                   let image = UIImage(contentsOfFile: iconURL.path) {
                    legacyImageCache.setObject(image, forKey: cacheKey)
                    return image
                }
            }
        }

        return nil
    }

}
