import Foundation

/// 只整理卡片文字，保留搜索、同步、播放和收藏需要的原始标题。
public struct LiveRoomCardText: Equatable, Sendable {
    public let title: String
    public let subtitle: String

    public init(title: String, host: String, subtitle: String, isLive: Bool,
                sourceName: @autoclosure () -> String?) {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let repeatsHost = isLive && !name.isEmpty &&
            (trimmed == "\(name) 正在直播" || trimmed == "\(name)正在直播")
        self.title = repeatsHost ? name : title
        if isLive, !name.isEmpty, (repeatsHost || trimmed == name),
           subtitle.trimmingCharacters(in: .whitespacesAndNewlines) == name {
            let source = sourceName()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.subtitle = source == name ? "" : source
        } else {
            self.subtitle = subtitle
        }
    }
}
