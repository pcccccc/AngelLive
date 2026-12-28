//
//  ContentProvider.swift
//  TopShelfExtension
//
//  Created by pangchong on 12/12/25.
//

import Darwin
@preconcurrency import TVServices
import AngelLiveCore

class ContentProvider: TVTopShelfContentProvider {

    // 基类 init 是 nonisolated,显式对齐,避免默认 MainActor 隔离下的重写隔离不匹配
    nonisolated override init() {
        super.init()
    }

    /// 单个请求超时时间（秒）
    private nonisolated static let singleRequestTimeout: TimeInterval = 8

    nonisolated override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        Logger.debug("[TopShelf] loadTopShelfContent() called", category: .app)

        // 优先使用宿主已刷新的展示快照。空快照同样是有效结果，不能回退
        // 到云端旧收藏；未发布过快照的安装仍沿用原有扩展路径。
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: TopShelfSnapshotStore.appGroupIdentifier
        ) {
            do {
                if let snapshot = try TopShelfSnapshotStore(containerURL: container).load() {
                    return Self.createTopShelfContent(from: snapshot)
                }
            } catch {
                Logger.warning("[TopShelf] Favorite snapshot could not be read.", category: .app)
                return nil
            }
        }

        guard let liveStreamers = await Self.loadLiveStreamers() else { return nil }
        return Self.createTopShelfContent(from: liveStreamers)
    }

    @concurrent
    nonisolated private static func loadLiveStreamers() async -> [LiveModel]? {
        await TopShelfPluginLoader.shared.reload()

        do {
            // 1. 从 CloudKit 读取收藏列表
            Logger.debug("[TopShelf] Fetching favorites from CloudKit...", category: .app)
            let favorites = try await FavoriteService.searchRecord()
                .filter { PlatformHostBehavior.resolvedContentCategory(for: $0) == .live }
            Logger.debug("[TopShelf] Found \(favorites.count) favorites", category: .app)

            guard !favorites.isEmpty else {
                Logger.debug("[TopShelf] No favorites, returning nil", category: .app)
                return nil
            }

            // 2. 并行获取直播状态，带整体超时保护
            let liveStreamers = await fetchLiveStatusWithTimeout(favorites: favorites)

            guard !liveStreamers.isEmpty else {
                Logger.debug("[TopShelf] No live streamers, returning nil", category: .app)
                return nil
            }

            return liveStreamers

        } catch {
            Logger.warning("[TopShelf] Error loading content.", category: .app)
            return nil
        }
    }

    /// 带超时保护的并行获取直播状态
    nonisolated private static func fetchLiveStatusWithTimeout(favorites: [LiveModel]) async -> [LiveModel] {
        let results = await AsyncDeadline.map(favorites) { favorite in
            await fetchSingleLiveStatus(favorite: favorite)
        }
        return results.compactMap { streamer in
            guard let streamer, streamer.liveState == LiveState.live.rawValue,
                  PlatformHostBehavior.resolvedContentCategory(for: streamer) == .live else { return nil }
            return streamer
        }
    }

    /// 获取单个主播的直播状态
    private nonisolated static func fetchSingleLiveStatus(favorite: LiveModel) async -> LiveModel? {
        do {
            return try await AsyncDeadline.run(
                timeout: .nanoseconds(Int64(singleRequestTimeout * 1_000_000_000)),
                timeoutError: CancellationError()
            ) {
                try await ApiManager.fetchLastestLiveInfo(liveModel: favorite)
            }
        } catch {
            Logger.warning("[TopShelf] Failed to fetch live status.", category: .app)
            return nil
        }
    }

    /// 展示快照只包含标题、图片和跳转地址，不在扩展中初始化插件或云同步。
    private nonisolated static func createTopShelfContent(from snapshot: TopShelfSnapshot) -> TVTopShelfSectionedContent? {
        guard !snapshot.items.isEmpty else { return nil }
        let items = snapshot.items.map { entry in
            let item = TVTopShelfSectionedItem(identifier: entry.identifier)
            item.imageShape = .hdtv
            item.title = entry.title
            if let imageURL = entry.imageURL {
                item.setImageURL(imageURL, for: .screenScale1x)
                item.setImageURL(imageURL, for: .screenScale2x)
            }
            item.displayAction = TVTopShelfAction(url: entry.actionURL)
            item.playAction = TVTopShelfAction(url: entry.actionURL)
            return item
        }
        let section = TVTopShelfItemCollection(items: items)
        section.title = "正在直播"
        return TVTopShelfSectionedContent(sections: [section])
    }

    /// 创建 Top Shelf 内容
    private nonisolated static func createTopShelfContent(from streamers: [LiveModel]) -> TVTopShelfSectionedContent {
        let items = streamers.compactMap { streamer -> TVTopShelfSectionedItem? in
            // 创建 item identifier
            let identifier = "\(streamer.liveType.rawValue)_\(streamer.roomId)"
            let item = TVTopShelfSectionedItem(identifier: identifier)

            // 设置图片为 16:9 宽屏比例，与房间列表卡片一致
            item.imageShape = .hdtv

            // 设置标题
            item.title = streamer.roomTitle + " - " + streamer.userName

            // 设置封面图片
            if let coverURL = URL(string: streamer.roomCover) {
                item.setImageURL(coverURL, for: .screenScale1x)
                item.setImageURL(coverURL, for: .screenScale2x)
            } else if let headURL = URL(string: streamer.userHeadImg) {
                item.setImageURL(headURL, for: .screenScale1x)
                item.setImageURL(headURL, for: .screenScale2x)
            }

            // 设置 Deep Link
            // URL 格式: simplelive://room/{platform}/{roomId}?userId={userId}
            var urlComponents = URLComponents()
            urlComponents.scheme = "simplelive"
            urlComponents.host = "room"
            urlComponents.path = "/\(streamer.liveType.rawValue)/\(streamer.roomId)"
            if !streamer.userId.isEmpty {
                urlComponents.queryItems = [URLQueryItem(name: "userId", value: streamer.userId)]
            }

            if let url = urlComponents.url {
                item.displayAction = TVTopShelfAction(url: url)
                item.playAction = TVTopShelfAction(url: url)
            }

            return item
        }

        // 创建 section
        let section = TVTopShelfItemCollection(items: items)
        section.title = "正在直播"

        return TVTopShelfSectionedContent(sections: [section])
    }
}

private actor TopShelfPluginLoader {
    static let shared = TopShelfPluginLoader()

    func reload() {
        do {
            try copyPublishedPlugins()
        } catch {
            Logger.warning("[TopShelf] Could not refresh local plugins.", category: .app)
        }
        do {
            try LiveParsePlugins.shared.reload()
        } catch {
            Logger.warning("[TopShelf] Could not reload local plugins.", category: .app)
        }
    }

    private func copyPublishedPlugins() throws {
        let fm = FileManager.default
        guard let container = fm.containerURL(
            forSecurityApplicationGroupIdentifier: TopShelfSnapshotStore.appGroupIdentifier
        ) else { return }
        let source = container.appendingPathComponent("LiveParse", isDirectory: true)
        guard fm.fileExists(atPath: source.appendingPathComponent("plugins").path) else { return }
        let destination = LiveParsePlugins.shared.storage.baseDirectory
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let staged = parent.appendingPathComponent(".LiveParse-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staged) }

        // A concurrent host swap must not mix one generation's state with
        // another's packages. Keep the previous local copy if the root changed.
        let generation = try fm.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
        try fm.copyItem(at: source, to: staged)
        guard let generation,
              try fm.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber == generation else { return }
        let flags = fm.fileExists(atPath: destination.path) ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(staged.path, destination.path, UInt32(flags)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
