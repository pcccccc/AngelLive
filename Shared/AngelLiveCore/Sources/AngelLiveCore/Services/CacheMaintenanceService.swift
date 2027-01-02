//
//  CacheMaintenanceService.swift
//  AngelLiveCore
//
//  统一管理 App 缓存大小的计算与清理：
//  - URLCache(.shared) 磁盘缓存
//  - tmp/ 临时目录
//  - LiveParse 插件旧版本(保留 pinnedVersion + lastGoodVersion + 最新版)
//
//  注意:Kingfisher 缓存大小/清理由各平台层(iOS/macOS/tvOS) 自行处理，
//  通过 `Sizes.imageCache` 字段汇总。
//

import Foundation

public struct CacheMaintenanceService: Sendable {

    public struct Sizes: Sendable, Equatable {
        public var imageCache: Int64
        public var urlCache: Int64
        public var tmp: Int64
        public var pluginOldVersions: Int64
        public var playlistGuide: Int64 = 0
        public var playlistArtwork: Int64 = 0
        public var playlistPreviewSnapshots: Int64 = 0

        public init(imageCache: Int64 = 0, urlCache: Int64 = 0, tmp: Int64 = 0, pluginOldVersions: Int64 = 0) {
            self.imageCache = imageCache
            self.urlCache = urlCache
            self.tmp = tmp
            self.pluginOldVersions = pluginOldVersions
        }

        public var total: Int64 {
            imageCache + urlCache + tmp + pluginOldVersions + playlistGuide + playlistArtwork + playlistPreviewSnapshots
        }

        public var formattedTotal: String {
            CacheMaintenanceService.formatBytes(total)
        }
    }

    // MARK: - 大小汇总(平台无关部分)

    /// 计算除 Kingfisher 之外的缓存大小(URLCache + tmp + 插件旧版本)。
    /// Kingfisher 由调用方追加到返回结果的 imageCache 字段。
    public static func computeNonImageSizes() -> Sizes {
        var sizes = Sizes()
        sizes.urlCache = Int64(URLCache.shared.currentDiskUsage)
        sizes.tmp = directorySize(at: FileManager.default.temporaryDirectory)
        sizes.pluginOldVersions = pluginOldVersionsSize()
        return sizes
    }

    // MARK: - 清理动作

    /// 清理 URLCache.shared 磁盘缓存与 tmp/ 临时文件。
    public static func clearURLCacheAndTmp() {
        // removeAllCachedResponses() 是异步的,currentDiskUsage 不会立刻归零。
        // 把 capacity 临时设回 0 再恢复,可强制刷新内部计数,避免设置页"首次点击清除后大小不变"的体验问题。
        let cache = URLCache.shared
        let originalDisk = cache.diskCapacity
        let originalMemory = cache.memoryCapacity
        cache.removeAllCachedResponses()
        cache.diskCapacity = 0
        cache.memoryCapacity = 0
        cache.diskCapacity = originalDisk
        cache.memoryCapacity = originalMemory

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let contents = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else {
            return
        }
        for url in contents {
            try? fm.removeItem(at: url)
        }
    }

    /// 清理所有 LiveParse 插件的旧版本(保留 pinnedVersion + lastGoodVersion + 每个 pluginId 最新版)。
    /// - Returns: 被删除的 (pluginId, version) 列表
    @discardableResult
    public static func prunePluginOldVersions() -> [(pluginId: String, version: String)] {
        let storage = LiveParsePlugins.shared.storage
        let state = storage.loadState()
        let fm = FileManager.default
        let pluginsRoot = storage.pluginsRootDirectory

        guard let pluginDirs = try? fm.contentsOfDirectory(
            at: pluginsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var removed: [(String, String)] = []
        for pluginDir in pluginDirs where pluginDir.hasDirectoryPath {
            let pluginId = pluginDir.lastPathComponent
            let removedForPlugin = pruneOldVersions(pluginId: pluginId, state: state.plugins[pluginId])
            removed.append(contentsOf: removedForPlugin.map { (pluginId, $0) })
        }
        return removed
    }

    /// 清理指定 pluginId 的旧版本(供 LiveParsePluginUpdater 在 activateInstalled 后调用)。
    /// - Returns: 被删除的版本号列表
    @discardableResult
    public static func prunePluginOldVersions(pluginId: String) -> [String] {
        prunePluginOldVersions(pluginId: pluginId, storage: LiveParsePlugins.shared.storage)
    }

    static func prunePluginOldVersions(pluginId: String, storage: LiveParsePluginStorage) -> [String] {
        let record = storage.loadState().plugins[pluginId]
        return pruneOldVersions(pluginId: pluginId, state: record, storage: storage)
    }

    // MARK: - 工具方法

    public static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles],
            errorHandler: nil
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                continue
            }
            let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0
            total += Int64(size)
        }
        return total
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    // MARK: - 图片缓存桥接 (避免在 Core 中依赖 Kingfisher)

    /// 把平台层(iOS/macOS/tvOS)的图片缓存能力桥接进 Service。
    /// 调用方各自构造一份(通常用 Kingfisher 的 `ImageCache.default`)。
    public struct ImageCacheBridge: Sendable {
        public let measureBytes: @Sendable () async -> Int64
        public let clearDisk: @Sendable () async -> Void
        public let clearMemory: @Sendable () -> Void

        public init(
            measureBytes: @Sendable @escaping () async -> Int64,
            clearDisk: @Sendable @escaping () async -> Void,
            clearMemory: @Sendable @escaping () -> Void
        ) {
            self.measureBytes = measureBytes
            self.clearDisk = clearDisk
            self.clearMemory = clearMemory
        }
    }

    /// 由实际写入者负责暂停、取消、等待、关库和删除。图片桥使用独立命名空间。
    public struct AsyncCacheBridge: Sendable {
        public let measure: @Sendable () async throws -> Int64
        public let clear: @Sendable () async throws -> Void

        public init(measure: @escaping @Sendable () async throws -> Int64,
                    clear: @escaping @Sendable () async throws -> Void) {
            self.measure = measure
            self.clear = clear
        }

        public static func guide(_ repository: GuideRepository = .shared) -> Self {
            Self(measure: { await repository.cacheBytes() }, clear: { try await repository.clearCache() })
        }
    }

    public struct PlaylistCaches: Sendable {
        public let guide: AsyncCacheBridge
        public let artwork: AsyncCacheBridge?
        public let snapshots: PreviewSnapshotStore

        public init(guide: AsyncCacheBridge = .guide(), artwork: AsyncCacheBridge? = nil,
                    snapshots: PreviewSnapshotStore = .shared) {
            self.snapshots = snapshots
            self.guide = guide
            self.artwork = artwork
        }

        public func sizes() async throws -> Sizes {
            var result = Sizes()
            result.playlistGuide = try await guide.measure()
            result.playlistArtwork = try await artwork?.measure() ?? 0
            result.playlistPreviewSnapshots = await snapshots.cacheBytes()
            return result
        }

        @discardableResult
        public func purgeAndMeasure() async throws -> Sizes {
            let token = await snapshots.pause()
            do {
                try await snapshots.deleteWhilePaused()
                try await guide.clear()
                try await artwork?.clear()
                let result = try await sizes()
                await snapshots.resume(token)
                return result
            } catch {
                await snapshots.resume(token)
                throw error
            }
        }
    }

    // MARK: - 统一清理入口

    /// 当前总缓存字节(图片缓存 + URLCache + tmp + 插件旧版本)。
    public static func currentTotalSize(imageCache: ImageCacheBridge,
                                        playlistCaches: PlaylistCaches = .init()) async -> Int64 {
        let sizes = await Task.detached(priority: .utility) {
            computeNonImageSizes()
        }.value
        let imageBytes = await imageCache.measureBytes()
        let base = sizes.total + imageBytes
        do { return try await base + playlistCaches.sizes().total }
        catch {
            Logger.warning("Playlist cache measurement unavailable", category: .general)
            return base
        }
    }

    /// 一次性清理所有缓存。`extraWork` 用于平台特殊收尾(如 tvOS 同步 App Group)。
    public static func purgeAll(
        imageCache: ImageCacheBridge,
        playlistCaches: PlaylistCaches = .init(),
        extraWork: (@Sendable () -> Void)? = nil
    ) async {
        do { try await playlistCaches.purgeAndMeasure() }
        catch { Logger.warning("Playlist cache purge incomplete", category: .general) }
        await imageCache.clearDisk()
        imageCache.clearMemory()

        await Task.detached(priority: .utility) {
            clearURLCacheAndTmp()
            prunePluginOldVersions()
            extraWork?()
        }.value
    }

    /// 清理 + 短轮询等统计 API 静下来,返回最终大小。
    ///
    /// purgeAll 完成后,Kingfisher/URLCache 的目录大小统计偶有数百毫秒延迟,
    /// 立即读出来仍可能是清理前的旧值。这里短轮询等盘真静下来。
    /// 阈值 `tolerance` 默认 512KB,容忍 sqlite WAL、Kingfisher 索引文件等正常残留。
    public static func purgeAllAndAwaitSettled(
        imageCache: ImageCacheBridge,
        playlistCaches: PlaylistCaches = .init(),
        extraWork: (@Sendable () -> Void)? = nil,
        tolerance: Int64 = 512 * 1024,
        maxPolls: Int = 8,
        pollIntervalNanos: UInt64 = 250_000_000
    ) async -> Int64 {
        let token = await playlistCaches.snapshots.pause()
        await purgeAll(imageCache: imageCache, playlistCaches: playlistCaches, extraWork: extraWork)

        var latest = await currentTotalSize(imageCache: imageCache, playlistCaches: playlistCaches)
        for _ in 0..<maxPolls where latest > tolerance {
            try? await Task.sleep(nanoseconds: pollIntervalNanos)
            latest = await currentTotalSize(imageCache: imageCache, playlistCaches: playlistCaches)
            if latest <= tolerance { break }
        }
        await playlistCaches.snapshots.resume(token)
        return latest
    }

    // MARK: - 私有

    /// 计算插件目录中所有"非最新且非保留"版本占用的字节数。
    private static func pluginOldVersionsSize() -> Int64 {
        let storage = LiveParsePlugins.shared.storage
        let state = storage.loadState()
        let fm = FileManager.default
        let pluginsRoot = storage.pluginsRootDirectory

        guard let pluginDirs = try? fm.contentsOfDirectory(
            at: pluginsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for pluginDir in pluginDirs where pluginDir.hasDirectoryPath {
            let pluginId = pluginDir.lastPathComponent
            let staleVersionDirs = staleVersionDirectories(
                pluginId: pluginId,
                state: state.plugins[pluginId]
            )
            for url in staleVersionDirs {
                total += directorySize(at: url)
            }
        }
        return total
    }

    /// 选出"应该被清理的"版本目录(保留 pinned + lastGood + 最新 semver)。
    private static func staleVersionDirectories(
        pluginId: String,
        state: LiveParsePluginState.PluginRecord?,
        storage: LiveParsePluginStorage = LiveParsePlugins.shared.storage
    ) -> [URL] {
        let versions = storage.listInstalledVersions(pluginId: pluginId).filter {
            $0.lastPathComponent.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/) != nil
        }
        guard versions.count > 1 else { return [] }

        let pairs: [(version: String, url: URL)] = versions.map { url in
            (version: url.lastPathComponent, url: url)
        }

        var keep: Set<String> = []
        if let pinned = state?.pinnedVersion {
            keep.insert(pinned)
        }
        if let lastGood = state?.lastGoodVersion {
            keep.insert(lastGood)
        }
        let sortedDescending = pairs.sorted { semverCompare($0.version, $1.version) > 0 }
        if let latest = sortedDescending.first {
            keep.insert(latest.version)
        }
        // 保留紧邻上一版本，确保升级后用户可一键回滚。
        if sortedDescending.count >= 2 {
            keep.insert(sortedDescending[1].version)
        }
        keep.formUnion(LiveParsePluginVersionLeaseRegistry.protectedVersions(pluginId: pluginId))

        return pairs.filter { !keep.contains($0.version) }.map(\.url)
    }

    @discardableResult
    private static func pruneOldVersions(
        pluginId: String,
        state: LiveParsePluginState.PluginRecord?,
        storage: LiveParsePluginStorage = LiveParsePlugins.shared.storage
    ) -> [String] {
        let stale = staleVersionDirectories(pluginId: pluginId, state: state, storage: storage)
        guard !stale.isEmpty else { return [] }

        let fm = FileManager.default
        var removed: [String] = []
        for url in stale {
            do {
                let directory = try storage.validatedPluginVersionDirectory(pluginId: pluginId, version: url.lastPathComponent)
                guard directory == url else { continue }
                try fm.removeItem(at: directory)
                LiveParsePluginStorage.bumpMutationRevision()
                removed.append(url.lastPathComponent)
            } catch {
                // 静默忽略单个版本的清理失败(下次启动还会尝试)
            }
        }
        return removed
    }

    private static func semverCompare(_ lhs: String, _ rhs: String) -> Int {
        AngelLiveCore.semverCompare(lhs, rhs)
    }
}
