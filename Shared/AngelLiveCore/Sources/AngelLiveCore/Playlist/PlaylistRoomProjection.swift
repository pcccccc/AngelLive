import CryptoKit
import Foundation

extension PlaylistPlatformService {
    // MARK: - 载荷构造

    static func categoriesPayload(for playlist: M3UPlaylist) -> [[String: Any]] {
        let groups = playlist.groups
        var subList: [[String: Any]] = []
        if groups.count > 1 {
            subList.append(category(id: allCategoryId, title: "全部"))
        }
        subList += groups.map { category(id: groupId($0), title: $0) }
        return [[
            "id": mainCategoryId,
            "title": "频道",
            "icon": "",
            "biz": "",
            "subList": subList
        ]]
    }

    private static func category(id: String, title: String) -> [String: Any] {
        ["id": id, "parentId": mainCategoryId, "title": title, "icon": "", "biz": ""]
    }

    static func roomPayload(_ channel: M3UPlaylistChannel) -> [String: Any] {
        let roomId = roomId(for: channel)
        return [
            // 频道没有「主播」，副标题位展示分组。
            "userName": channel.group,
            "roomTitle": channel.name,
            "roomCover": channel.logo ?? "",
            "userHeadImg": channel.logo ?? "",
            "liveState": "1",
            "userId": roomId,
            "roomId": roomId
        ]
    }

    static func page<T>(_ items: [T], page: Int) -> [T] {
        let index = max(page, 1) - 1
        guard !items.isEmpty, index <= (items.count - 1) / pageSize else { return [] }
        return Array(items.dropFirst(index * pageSize).prefix(pageSize))
    }

    /// 不含 URL：线路变化、列表刷新后收藏仍可命中；同名多行已合并为同一频道。
    static func roomId(for channel: M3UPlaylistChannel) -> String {
        stableHash("\(channel.group)|\(channel.name)")
    }

    static func groupId(_ group: String) -> String {
        "g" + stableHash(group)
    }

    static func stableHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
