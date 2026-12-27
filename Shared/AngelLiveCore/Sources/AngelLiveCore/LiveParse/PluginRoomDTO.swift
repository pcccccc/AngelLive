import Foundation

/// 插件房间数据的兼容解码模型。
///
/// 插件历史上会把部分标识和计数字段编码成数字或布尔值，因此这里统一按字符串接收；
/// 是否具备可导航的稳定身份，由具体宿主服务在解码后校验。
public struct PluginRoomDTO: Decodable, Equatable, Sendable {
    public let userName: String
    public let roomTitle: String
    public let roomCover: String
    public let userHeadImg: String
    public let liveState: String?
    public let userId: String
    public let roomId: String
    public let liveWatchedCount: String?
    /// 竖版海报可选扩展字段（老插件不返回时均为 nil）。
    public let badgeText: String?
    public let episodeSummary: String?
    public let rating: String?
    public let year: String?
    public let isCompleted: Bool?

    public init(
        userName: String,
        roomTitle: String,
        roomCover: String,
        userHeadImg: String,
        liveState: String?,
        userId: String,
        roomId: String,
        liveWatchedCount: String?,
        badgeText: String? = nil,
        episodeSummary: String? = nil,
        rating: String? = nil,
        year: String? = nil,
        isCompleted: Bool? = nil
    ) {
        self.userName = userName
        self.roomTitle = roomTitle
        self.roomCover = roomCover
        self.userHeadImg = userHeadImg
        self.liveState = liveState
        self.userId = userId
        self.roomId = roomId
        self.liveWatchedCount = liveWatchedCount
        self.badgeText = badgeText
        self.episodeSummary = episodeSummary
        self.rating = rating
        self.year = year
        self.isCompleted = isCompleted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        userName = container.decodeLossyStringIfPresent(forKey: .userName) ?? ""
        roomTitle = container.decodeLossyStringIfPresent(forKey: .roomTitle) ?? ""
        roomCover = container.decodeLossyStringIfPresent(forKey: .roomCover) ?? ""
        userHeadImg = container.decodeLossyStringIfPresent(forKey: .userHeadImg) ?? ""
        liveState = container.decodeLossyStringIfPresent(forKey: .liveState)
        userId = container.decodeLossyStringIfPresent(forKey: .userId) ?? ""
        roomId = container.decodeLossyStringIfPresent(forKey: .roomId) ?? ""
        liveWatchedCount = container.decodeLossyStringIfPresent(forKey: .liveWatchedCount)
        badgeText = container.decodeLossyStringIfPresent(forKey: .badgeText)
        episodeSummary = container.decodeLossyStringIfPresent(forKey: .episodeSummary)
        rating = container.decodeLossyStringIfPresent(forKey: .rating)
        year = container.decodeLossyStringIfPresent(forKey: .year)
        isCompleted = container.decodeLossyBoolIfPresent(forKey: .isCompleted)
    }

    private enum CodingKeys: String, CodingKey {
        case userName
        case roomTitle
        case roomCover
        case userHeadImg
        case liveState
        case userId
        case roomId
        case liveWatchedCount
        case badgeText
        case episodeSummary
        case rating
        case year
        case isCompleted
    }

    public func toLiveModel(liveType: LiveType) -> LiveModel {
        LiveModel(
            userName: userName,
            roomTitle: roomTitle,
            roomCover: roomCover,
            userHeadImg: userHeadImg,
            liveType: liveType,
            liveState: liveState,
            userId: userId,
            roomId: roomId,
            liveWatchedCount: liveWatchedCount,
            badgeText: badgeText,
            episodeSummary: episodeSummary,
            rating: rating,
            year: year,
            isCompleted: isCompleted
        )
    }
}

extension KeyedDecodingContainer {
    func decodeLossyStringIfPresent(forKey key: Key) -> String? {
        if let value = try? decode(String.self, forKey: key) {
            return value
        }
        if let value = try? decode(Int.self, forKey: key) {
            return String(value)
        }
        if let value = try? decode(Double.self, forKey: key) {
            return String(value)
        }
        if let value = try? decode(Bool.self, forKey: key) {
            return value ? "true" : "false"
        }
        return nil
    }

    func decodeLossyIntIfPresent(forKey key: Key) -> Int? {
        if let value = try? decode(Int.self, forKey: key) {
            return value
        }
        if let value = try? decode(String.self, forKey: key), let intValue = Int(value) {
            return intValue
        }
        return nil
    }

    func decodeLossyBoolIfPresent(forKey key: Key) -> Bool? {
        if let value = try? decode(Bool.self, forKey: key) {
            return value
        }
        if let value = try? decode(Int.self, forKey: key) {
            return value != 0
        }
        if let value = try? decode(String.self, forKey: key) {
            switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes":
                return true
            case "false", "0", "no":
                return false
            default:
                return nil
            }
        }
        return nil
    }
}
