import Foundation

// MARK: - 内容展示与收藏分类模型

/// 平台内容展示形态，用于统一驱动列表页卡片比例、交互路由与文案语义。
public enum PlatformContentPresentationKind: String, Codable, Sendable, Equatable, Hashable {
    case live
    case shortDrama
    case longVideo
    case vod

    public var isOnDemand: Bool {
        self != .live
    }

    public var usesPosterPresentation: Bool {
        isOnDemand
    }

    public var favoriteCategory: FavoriteContentCategory {
        switch self {
        case .live: .live
        case .shortDrama: .shortDrama
        case .longVideo, .vod: .longVideo
        }
    }
}

/// 收藏条目的持久化内容归类。
///
/// 用于在插件未安装或已卸载时保留直播与点播/短剧的分类归属；
/// 当对应插件已安装时，宿主始终优先以当前已选版本 manifest 为准。
public enum FavoriteContentCategory: String, Codable, Sendable, Equatable, Hashable {
    case live
    case shortDrama
    case longVideo

    public init?(storageValue: String) {
        switch storageValue.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "live":
            self = .live
        case "shortDrama":
            self = .shortDrama
        case "longVideo", "vod":
            self = .longVideo
        default:
            return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        guard let category = Self(storageValue: rawValue) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported FavoriteContentCategory: \(rawValue)"
            )
        }
        self = category
    }

    public var isOnDemand: Bool {
        self != .live
    }

    public var segment: FavoriteContentSegment {
        isOnDemand ? .onDemand : .live
    }

    public var displayTitle: String {
        switch self {
        case .live: "直播"
        case .shortDrama: "短剧"
        case .longVideo: "长视频"
        }
    }
}

/// 已安装插件提供的两种能力。历史只看安装状态，收藏标题还要包含尚未移除的作品。
public struct OnDemandCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let shortDrama = Self(rawValue: 1 << 0)
    public static let longVideo = Self(rawValue: 1 << 1)

    init(_ category: FavoriteContentCategory) {
        switch category {
        case .live: self = []
        case .shortDrama: self = .shortDrama
        case .longVideo: self = .longVideo
        }
    }

    public var historyTabs: [HistoryContentKind] {
        var tabs: [HistoryContentKind] = [.live]
        if contains(.shortDrama) { tabs.append(.shortDrama) }
        if contains(.longVideo) { tabs.append(.vod) }
        return tabs
    }

    public func historySelection(_ selected: HistoryContentKind) -> HistoryContentKind {
        historyTabs.contains(selected) ? selected : .live
    }

    var title: String? {
        if isEmpty { return nil }
        if self == .shortDrama { return OnDemandFavoriteFilter.shortDrama.displayTitle }
        if self == .longVideo { return OnDemandFavoriteFilter.longVideo.displayTitle }
        return FavoriteContentSegment.onDemand.displayTitle
    }
}

/// 收藏页顶部分段维度：直播 vs 影视与短剧。
public enum FavoriteContentSegment: String, CaseIterable, Identifiable, Codable, Sendable, Equatable, Hashable {
    case live
    case onDemand

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .live: "直播"
        case .onDemand: "影视与短剧"
        }
    }
}

/// 影视与短剧收藏页内的轻量筛选维度。
public enum OnDemandFavoriteFilter: String, CaseIterable, Identifiable, Codable, Sendable, Equatable, Hashable {
    case all
    case longVideo
    case shortDrama

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .all: "全部"
        case .longVideo: "影视"
        case .shortDrama: "短剧"
        }
    }

    public func matches(_ category: FavoriteContentCategory) -> Bool {
        switch self {
        case .all: category.isOnDemand
        case .longVideo: category == .longVideo
        case .shortDrama: category == .shortDrama
        }
    }
}

/// 影视与短剧收藏排序方式。
public enum OnDemandFavoriteSortOrder: String, CaseIterable, Identifiable, Codable, Sendable, Equatable, Hashable {
    case recentlyWatched
    case favoriteOrder

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .recentlyWatched: "最近观看"
        case .favoriteOrder: "收藏顺序"
        }
    }
}

// MARK: - 竖版海报列表展示配置

/// 长视频与短剧共用的竖版海报展示配置与元数据提取策略。
public struct OnDemandListProfile: Equatable, Hashable, Sendable {
    /// 经典电影/剧集竖版海报宽高比 (2:3)。
    public static let posterAspectRatio = PosterCardMetrics.aspectRatio
    /// 竖版海报卡片主标题最大行数。
    public static let posterTitleLineLimit: Int = 2
    /// 竖版海报卡片副信息最大行数。
    public static let posterSubtitleLineLimit: Int = 1

    public let kind: PlatformContentPresentationKind
    public let emptyTitle: String
    public let emptyMessage: String
    public let emptySymbolName: String
    public let searchPrompt: String

    public init(
        kind: PlatformContentPresentationKind,
        emptyTitle: String,
        emptyMessage: String,
        emptySymbolName: String,
        searchPrompt: String
    ) {
        self.kind = kind
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.emptySymbolName = emptySymbolName
        self.searchPrompt = searchPrompt
    }

    public var favoriteCategory: FavoriteContentCategory {
        kind.favoriteCategory
    }

    public var isShortDrama: Bool {
        kind == .shortDrama
    }

    public var isLongVideo: Bool {
        kind == .longVideo || kind == .vod
    }

    public static func profile(for kind: PlatformContentPresentationKind) -> OnDemandListProfile {
        switch kind {
        case .shortDrama:
            return OnDemandListProfile(
                kind: .shortDrama,
                emptyTitle: "暂无短剧",
                emptyMessage: "换个分类看看，或稍后再试",
                emptySymbolName: "film",
                searchPrompt: "搜索短剧名称"
            )
        case .longVideo, .vod:
            return OnDemandListProfile(
                kind: kind,
                emptyTitle: "暂无影片",
                emptyMessage: "换个分类看看，或稍后再试",
                emptySymbolName: "film",
                searchPrompt: "搜索片名或剧名"
            )
        case .live:
            return OnDemandListProfile(
                kind: .live,
                emptyTitle: "暂无直播",
                emptyMessage: "换个分类看看，或稍后再试",
                emptySymbolName: "tv",
                searchPrompt: "搜索主播名或房间标题"
            )
        }
    }

    public static func profile(forCategory category: FavoriteContentCategory) -> OnDemandListProfile {
        switch category {
        case .live: profile(for: .live)
        case .shortDrama: profile(for: .shortDrama)
        case .longVideo: profile(for: .longVideo)
        }
    }

    /// 提取海报封面轻角标，仅使用模型中真实存在的字段。
    public func badgeText(for room: LiveModel) -> String? {
        let candidates: [String?]
        if isShortDrama {
            candidates = [
                room.episodeSummary,
                room.badgeText,
                room.isCompleted == true ? "已完结" : nil,
                room.liveWatchedCount
            ]
        } else {
            candidates = [
                room.rating,
                room.badgeText,
                room.episodeSummary,
                room.isCompleted == true ? "已完结" : nil,
                room.liveWatchedCount
            ]
        }
        for candidate in candidates {
            if let text = Self.normalizedText(candidate), !Self.duplicates(text, room.roomTitle) {
                return text
            }
        }
        return nil
    }

    /// 提取封面下方的单行副信息；有本地续播进度时优先展示进度文案。
    public func subtitleText(
        for room: LiveModel,
        progressSummary: OnDemandFavoriteProgressSummary? = nil,
        platformDisplayName: String? = nil,
        includesPlatformName: Bool = false,
        displayedBadge: String? = nil,
        compact: Bool = false
    ) -> String? {
        var parts: [String] = []
        let source = includesPlatformName ? Self.normalizedText(platformDisplayName) : nil
        if let progressText = Self.normalizedText(progressSummary?.displayText) {
            if compact { return progressText }
            parts.append(progressText)
        } else if compact, let source {
            return source
        } else {
            if isLongVideo, let year = Self.normalizedText(room.year) {
                parts.append(year)
            }
            if isShortDrama, let episodeSummary = Self.normalizedText(room.episodeSummary),
               !Self.duplicates(episodeSummary, displayedBadge ?? "") {
                parts.append(episodeSummary)
            }
            if let userName = Self.normalizedText(room.userName),
               !Self.duplicates(userName, room.roomTitle),
               !Self.duplicates(userName, displayedBadge ?? ""),
               !Self.duplicates(userName, platformDisplayName ?? ""),
               !parts.contains(where: { Self.duplicates($0, userName) }) {
                parts.append(userName)
            }
        }

        if let sourceName = source,
           !parts.contains(where: { Self.duplicates($0, sourceName) }) {
            parts.append(sourceName)
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func normalizedText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "-" else { return nil }
        return trimmed
    }

    private static func duplicates(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }
}
