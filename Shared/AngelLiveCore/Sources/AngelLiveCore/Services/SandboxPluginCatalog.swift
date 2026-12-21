//
//  SandboxPluginCatalog.swift
//  AngelLiveCore
//
//  仅从沙盒插件目录读取已安装插件信息，禁止回退到 LiveParse 内置插件。
//

import Foundation
import os

public struct SandboxPluginMetadata: Sendable, Hashable {
    public let pluginId: String
    public let version: String
    public let displayName: String?
    public let liveTypes: [String]
    public let requiresLogin: Bool
    public let hostBehavior: ManifestHostBehavior?

    public init(
        pluginId: String,
        version: String,
        displayName: String?,
        liveTypes: [String],
        requiresLogin: Bool = false,
        hostBehavior: ManifestHostBehavior? = nil
    ) {
        self.pluginId = pluginId
        self.version = version
        self.displayName = displayName
        self.liveTypes = liveTypes
        self.requiresLogin = requiresLogin
        self.hostBehavior = hostBehavior
    }
}

public enum SandboxPluginCatalog {
    private typealias Snapshot = (path: String, revision: UInt64, plugins: [String: SandboxPluginMetadata])
    // The lock owns the shared root's revision-tagged metadata; scans occur outside it.
    private static let cache = OSAllocatedUnfairLock(initialState: Optional<Snapshot>.none)

    /// 返回每个 pluginId 在沙盒中已安装的最高版本 manifest 信息。
    public static func installedPluginMap() -> [String: SandboxPluginMetadata] {
        installedPluginMap(storage: LiveParsePlugins.shared.storage)
    }

    static func installedPluginMap(storage: LiveParsePluginStorage) -> [String: SandboxPluginMetadata] {
        let path = storage.pluginsRootDirectory.standardizedFileURL.path
        guard path == LiveParsePlugins.shared.storage.pluginsRootDirectory.standardizedFileURL.path else {
            return scanInstalledPlugins(storage: storage)
        }
        while true {
            let revision = LiveParsePluginStorage.currentMutationRevision
            if let cached = cache.withLock({ $0 }), cached.path == path, cached.revision == revision {
                return cached.plugins
            }
            let plugins = scanInstalledPlugins(storage: storage)
            let isCurrent = cache.withLock {
                guard revision == LiveParsePluginStorage.currentMutationRevision else { return false }
                $0 = (path, revision, plugins)
                return true
            }
            if isCurrent { return plugins }
        }
    }

    private static func scanInstalledPlugins(storage: LiveParsePluginStorage) -> [String: SandboxPluginMetadata] {
        let pluginsRoot = storage.pluginsRootDirectory

        guard let pluginDirs = try? FileManager.default.contentsOfDirectory(
            at: pluginsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }

        var result: [String: SandboxPluginMetadata] = [:]

        for pluginDir in pluginDirs {
            let values = try? pluginDir.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }

            let pluginId = pluginDir.lastPathComponent
            let versions = storage.listInstalledVersions(pluginId: pluginId)
            var best: SandboxPluginMetadata?

            for versionDir in versions {
                let manifestURL = versionDir.appendingPathComponent("manifest.json", isDirectory: false)
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? JSONDecoder().decode(LiveParsePluginManifest.self, from: data),
                      manifest.pluginId == pluginId else {
                    continue
                }

                let entryURL = versionDir.appendingPathComponent(manifest.entry, isDirectory: false)
                guard FileManager.default.fileExists(atPath: entryURL.path) else {
                    continue
                }

                let metadata = SandboxPluginMetadata(
                    pluginId: manifest.pluginId,
                    version: manifest.version,
                    displayName: manifest.displayName,
                    liveTypes: manifest.liveTypes,
                    requiresLogin: manifest.requiresLogin,
                    hostBehavior: manifest.hostBehavior
                )

                if let current = best {
                    if semverCompare(metadata.version, current.version) > 0 {
                        best = metadata
                    }
                } else {
                    best = metadata
                }
            }

            if let best {
                result[pluginId] = best
            }
        }

        return result
    }

    public static func installedPluginIds() -> [String] {
        installedPluginMap().keys.sorted()
    }

    public static func isInstalled(pluginId: String) -> Bool {
        installedPluginMap()[pluginId] != nil
    }

    public static func availablePlatforms(installedPluginIds: [String]? = nil) -> [LiveParseJSPlatform] {
        let pluginMap = installedPluginMap()
        let idFilter = installedPluginIds.map(Set.init)

        return LiveParseJSPlatformManager.availablePlatforms.filter { platform in
            // 原生来源独立于已安装插件列表。
            if platform.isHostProvided { return true }
            if let idFilter, !idFilter.contains(platform.pluginId) {
                return false
            }
            guard let metadata = pluginMap[platform.pluginId] else {
                return false
            }
            // liveTypes 缺失时按 pluginId == liveType 兼容
            if metadata.liveTypes.isEmpty {
                return true
            }
            return metadata.liveTypes.contains(platform.liveType.rawValue)
        }
    }

    public static func platform(for liveType: LiveType) -> LiveParseJSPlatform? {
        // An empty bookmark list hides the catalog entry. A migrated history
        // room can still be opened by ID through the native service.
        if DirectStreamPlatformIdentity.isDirectStream(liveType) { return DirectStreamPlatformIdentity.platform }
        return availablePlatforms().first { $0.liveType == liveType }
    }

}
