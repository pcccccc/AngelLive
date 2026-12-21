import Foundation

public enum DirectStreamPlatformIdentity {
    public static let rawValue = "direct_streams"
    public static let liveType = LiveType(stringLiteral: rawValue)
    public static let displayName = "我的直链"
    public static let platformDescription = "自定义直播与视频直链"

    public static func isDirectStream(_ rawValue: String) -> Bool {
        rawValue == Self.rawValue
    }

    public static func isDirectStream(_ liveType: LiveType) -> Bool {
        isDirectStream(liveType.rawValue)
    }

    public static var platform: LiveParseJSPlatform {
        LiveParseJSPlatform(
            pluginId: rawValue, liveTypes: [liveType], platformName: displayName,
            platformDescription: platformDescription
        )
    }
}

public extension LiveModel {
    static func directStream(from bookmark: StreamBookmark) -> LiveModel {
        LiveModel(
            userName: bookmark.title, roomTitle: bookmark.title, roomCover: "", userHeadImg: "",
            liveType: DirectStreamPlatformIdentity.liveType, liveState: LiveState.live.rawValue,
            userId: bookmark.id, roomId: bookmark.id, liveWatchedCount: nil
        )
    }
}

/// Only saved streams appear in the catalog. A migrated history ID can still resolve
/// to a playable address without making that item a bookmark.
public actor DirectStreamPlatformService {
    public static let shared = DirectStreamPlatformService(
        bookmarks: .shared, fetcher: URLSessionPlaylistFetcher(),
        legacyLookup: { StandaloneHistoryStore().bookmark(id: $0) }
    )

    private let bookmarks: StreamBookmarkService
    private let fetcher: any PlaylistFetching
    private let legacyLookup: @MainActor @Sendable (String) -> StreamBookmark?

    init(
        bookmarks: StreamBookmarkService = .shared,
        fetcher: any PlaylistFetching = URLSessionPlaylistFetcher(),
        history: StandaloneHistoryStore? = nil
    ) {
        self.init(bookmarks: bookmarks, fetcher: fetcher, legacyLookup: { history?.bookmark(id: $0) })
    }

    private init(
        bookmarks: StreamBookmarkService, fetcher: any PlaylistFetching,
        legacyLookup: @escaping @MainActor @Sendable (String) -> StreamBookmark?
    ) {
        self.bookmarks = bookmarks
        self.fetcher = fetcher
        self.legacyLookup = legacyLookup
    }

    public func originalStreamURL(roomId: String) async -> URL? {
        guard let bookmark = await resolve(roomId) else { return nil }
        return UnifiedSourceInputClassifier.playableURL(bookmark.url)
    }

    /// Call after actual playback begins. Probing a stream must not change recency.
    public func markPlaybackStarted(roomId: String) async {
        await bookmarks.updateLastPlayed(id: roomId, waitForCloud: false)
    }

    func handle(_ request: PlaylistPlatformRequest) async throws -> Data {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        switch request {
        case .categories:
            let all = LiveCategoryModel(
                id: PlaylistPlatformService.allCategoryId, parentId: "streams", title: "全部直链", icon: ""
            )
            return try encoder.encode([LiveMainListModel(id: all.parentId, title: "直链", icon: "", subList: [all])])
        case .rooms(let categoryId, let page):
            guard categoryId.isEmpty || categoryId == PlaylistPlatformService.allCategoryId else {
                return try encoder.encode([LiveModel]())
            }
            return try encoder.encode(rooms(page: page))
        case .search(let keyword, let page):
            let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return try encoder.encode([LiveModel]()) }
            return try encoder.encode(rooms(page: page) {
                $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query)
            })
        case .roomDetail(let roomId):
            guard let bookmark = await resolve(roomId) else { throw Self.missingStream }
            return try encoder.encode(LiveModel.directStream(from: bookmark))
        case .liveState(let roomId):
            let state: LiveState = await resolve(roomId) == nil ? .close : .live
            return try encoder.encode(["liveState": state.rawValue])
        case .playback(let roomId):
            guard let bookmark = await resolve(roomId) else { throw Self.missingStream }
            guard let url = UnifiedSourceInputClassifier.playableURL(bookmark.url) else {
                throw LiveParseError.liveParseError("直链地址无效", "请检查播放地址后重试。")
            }
            let line = M3UPlaylistLine(url: url.absoluteString)
            let qualities = try await PlaylistPlatformService.qualities(for: line, fetcher: fetcher)
            try Task.checkCancellation()
            let payload = PlaylistPlatformService.linePayload(
                line, index: 0, qualities: qualities, roomId: bookmark.id, liveType: DirectStreamPlatformIdentity.rawValue
            )
            return try JSONSerialization.data(withJSONObject: [payload])
        case .unsupported:
            throw LiveParseError.liveParseError("不支持的操作", "直链平台不支持此操作。")
        }
    }

    private func rooms(page: Int, matching: (StreamBookmark) -> Bool = { _ in true }) -> [LiveModel] {
        let ordered = bookmarks.currentBookmarksSnapshot().filter(matching).sorted {
            ($0.lastPlayedAt ?? $0.addedAt) > ($1.lastPlayedAt ?? $1.addedAt)
        }
        return PlaylistPlatformService.page(ordered, page: page).map(LiveModel.directStream(from:))
    }

    private func resolve(_ roomId: String) async -> StreamBookmark? {
        let id = roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        if let bookmark = bookmarks.bookmark(id: id) { return bookmark }
        return await legacyLookup(id)
    }

    private static let missingStream = LiveParseError.liveParseError("直链不可用", "该直链已删除或尚未同步到此设备。")
}
