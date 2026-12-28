import Foundation

public extension HomeSectionEntry {
    /// Home sections share one source even if the same work occurs in multiple rails.
    var usesPosters: Bool { PlatformHostBehavior.isOnDemand(liveType) }
}

public extension PluginHomeCategoryRoute {
    var presentation: OnDemandListProfile {
        .profile(for: PlatformHostBehavior.presentationKind(for: liveType))
    }
}

/// Keep original request indices for the TV focus engine, play queue and pagination.
public struct RoomSearchSection: Identifiable, Sendable {
    public struct Item: Identifiable, Sendable {
        public let index: Int
        public let room: LiveModel
        public var id: String { room.id }
    }

    public let id: FavoriteContentSegment
    public let displayTitle: String
    public let items: [Item]
    public var usesPosters: Bool { id == .onDemand }

    public static func sections(for rooms: [LiveModel]) -> [Self] {
        sections(for: rooms, installedCategory: PlatformHostBehavior.installedPluginContentCategory(for:))
    }

    static func sections(for rooms: [LiveModel], installedCategory: (LiveType) -> FavoriteContentCategory?) -> [Self] {
        var categories: [LiveType: FavoriteContentCategory] = [:]
        var unknown = Set<LiveType>()
        var live: [Item] = []
        var posters: [Item] = []
        var kinds: OnDemandCapabilities = []
        for (index, room) in rooms.enumerated() {
            if categories[room.liveType] == nil, !unknown.contains(room.liveType) {
                if let category = installedCategory(room.liveType) { categories[room.liveType] = category }
                else { unknown.insert(room.liveType) }
            }
            let item = Item(index: index, room: room)
            let category = categories[room.liveType] ?? room.contentCategory ?? .live
            if category.isOnDemand {
                kinds.formUnion(OnDemandCapabilities(category))
                posters.append(item)
            } else {
                live.append(item)
            }
        }
        var result: [Self] = []
        if !live.isEmpty { result.append(Self(id: .live, displayTitle: FavoriteContentSegment.live.displayTitle, items: live)) }
        if let title = kinds.title { result.append(Self(id: .onDemand, displayTitle: title, items: posters)) }
        return result
    }
}

public enum HistoryContentKind: String, CaseIterable, Identifiable, Sendable {
    case live = "直播"
    case shortDrama = "短剧"
    case vod = "点播"

    public var id: Self { self }
    public var identifier: String {
        switch self {
        case .live: "live"
        case .shortDrama: "drama"
        case .vod: "vod"
        }
    }

    public var clearMessage: String {
        self == .live ? "确定要清空直播观看记录吗？" : "确定要清空\(rawValue)观看记录吗？续播进度仍会保留。"
    }

    public var emptyMessage: String {
        switch self {
        case .live: "开始观看直播后，最近打开的内容会显示在这里。"
        case .shortDrama: "开始观看短剧后，最近播放的剧集和进度会显示在这里。"
        case .vod: "播放电影或剧集后，可在这里继续观看。"
        }
    }
}

/// A missing or reassigned source must not make a local record unremovable or open another tenant.
public enum PosterHistoryItem: Sendable, Identifiable {
    case drama(ShortDramaHistoryEntry)
    case vod(VodHistoryEntry)

    public enum ID: Hashable, Sendable {
        case drama(ShortDramaProgressKey)
        case vod(VodProgressKey)
    }
    public var id: ID {
        switch self {
        case .drama(let entry): .drama(entry.key)
        case .vod(let entry): .vod(entry.key)
        }
    }

    public var identifier: String {
        switch self {
        case .drama(let entry): "drama.\(entry.key.pluginID).\(entry.key.roomID)"
        case .vod(let entry): "vod.\(entry.key.pluginID).\(entry.key.workID)"
        }
    }

    @MainActor public var progress: OnDemandFavoriteProgressSummary {
        switch self {
        case .drama(let entry): OnDemandProgressLookup.makeSummary(from: entry)
        case .vod(let entry): OnDemandProgressLookup.makeSummary(from: entry)
        }
    }

    @MainActor public var playbackRoom: LiveModel? {
        switch self {
        case .drama(let entry):
            guard let room = entry.room,
                  LiveParseJSPlatformManager.platform(for: room.liveType)?.pluginId == entry.key.pluginID,
                  PlatformHostBehavior.presentationKind(for: room.liveType) == .shortDrama else { return nil }
            return room
        case .vod(let entry):
            let pluginID = entry.key.pluginID
            guard SandboxPluginCatalog.isInstalled(pluginId: pluginID),
                  let platform = LiveParseJSPlatformManager.platform(forPluginId: pluginID),
                  LiveParseJSPlatformManager.platform(for: platform.liveType)?.pluginId == pluginID else { return nil }
            let room = entry.makeRoom(liveType: platform.liveType, source: platform.displayName)
            return VodHostRouting.isVod(room) ? room : nil
        }
    }

    @MainActor public var displayRoom: LiveModel {
        if let room = playbackRoom { return room }
        switch self {
        case .drama(let entry):
            var room = entry.makeRoom(liveType: .placeholder)
            room.contentCategory = .shortDrama
            return room
        case .vod(let entry):
            return entry.makeRoom(liveType: .placeholder, source: "")
        }
    }

    @MainActor public func remove(drama: ShortDramaProgressStore, vod: VodProgressStore) throws {
        switch self {
        case .drama(let entry): try drama.removeHistory(for: entry.key)
        case .vod(let entry): try vod.removeHistory(for: entry.key)
        }
    }
}

extension VodHistoryEntry {
    func makeRoom(liveType: LiveType, source: String) -> LiveModel {
        LiveModel(userName: source, roomTitle: title, roomCover: coverURL ?? "", userHeadImg: "",
                  liveType: liveType, liveState: nil, userId: "", roomId: key.workID,
                  liveWatchedCount: nil, contentCategory: .longVideo)
    }
}
