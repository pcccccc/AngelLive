import Foundation

/// 收藏列表的稳定身份。状态分组的首个来源可能变化，平台分组的显示名也可能相同。
public struct FavoriteListContent: Sendable {
    public enum Section: Hashable, Sendable {
        case status(String?)
        case platform(String)
        case posters
        case placeholder
    }

    public enum Item: Hashable, Sendable {
        case room(key: String, occurrence: Int)
        case placeholder
    }

    public private(set) var sections: [Section] = []
    public private(set) var groups: [Section: FavoriteLiveSectionModel] = [:]
    public private(set) var items: [Section: [Item]] = [:]
    public private(set) var rooms: [Item: LiveModel] = [:]

    public enum Update: Equatable, Sendable {
        case inPlace, deferRegroup, regroup, replace
    }

    /// 同批成员的直播状态可能分多次返回。合并前台重排，用户切换、增删和搜索仍立即生效。
    public func update(from previous: Self, refreshing: Bool) -> Update {
        if sections == previous.sections, items == previous.items { return .inPlace }
        guard !rooms.isEmpty, rooms.keys == previous.rooms.keys,
              groups[.posters] == nil, previous.groups[.posters] == nil else { return .replace }
        return refreshing ? .deferRegroup : .regroup
    }

    public init(groups: [FavoriteLiveSectionModel], segment: FavoriteContentSegment,
                byPlatform: Bool, key: (LiveModel) -> String) {
        var occurrences: [String: Int] = [:]
        for group in groups where !group.roomList.isEmpty {
            let section: Section
            switch segment {
            case .onDemand: section = .posters
            case .live where byPlatform: section = .platform(group.type.rawValue)
            case .live: section = .status(group.roomList.first?.liveState)
            }
            if self.groups[section] == nil {
                sections.append(section)
                self.groups[section] = group
            } else {
                self.groups[section]?.roomList.append(contentsOf: group.roomList)
            }
            for room in group.roomList {
                let identity = key(room)
                // 兼容旧数据中重复的收藏身份，不丢成员也不向差量数据源提交重复标识。
                let item = Item.room(key: identity, occurrence: occurrences[identity, default: 0])
                occurrences[identity, default: 0] += 1
                items[section, default: []].append(item)
                rooms[item] = room
            }
        }
        if sections.isEmpty {
            sections = [.placeholder]
            items[.placeholder] = [.placeholder]
        }
    }
}

/// 仅修正同一批收藏重分组时布局自身产生的位移。手势、原生回弹和安全区调整都由系统处理。
public struct FavoriteListViewport: Sendable {
    private let bounds: CGRect
    private let topInset: CGFloat
    private let bottomInset: CGFloat
    private let moving: Bool

    public init(bounds: CGRect, topInset: CGFloat, bottomInset: CGFloat, moving: Bool) {
        self.bounds = bounds
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.moving = moving
    }

    public func offsetToRestore(after next: Self, contentHeight: CGFloat) -> CGFloat? {
        let y = bounds.minY
        guard !moving, !next.moving, bounds.size == next.bounds.size,
              topInset == next.topInset, bottomInset == next.bottomInset,
              y != next.bounds.minY, y >= -topInset,
              y <= max(-topInset, contentHeight + bottomInset - bounds.height) else { return nil }
        return y
    }
}
