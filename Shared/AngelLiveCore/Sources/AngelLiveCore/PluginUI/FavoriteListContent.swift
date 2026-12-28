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
