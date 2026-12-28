//
//  LiveModel.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/10/8.
//

import Foundation
import Alamofire
import CloudKit

public struct LiveModel: Identifiable, Codable, Equatable, Hashable, Sendable {

    /// 稳定身份:平台 + roomId。与 `AppFavoriteModel.favoriteUniqueKey` 的主键口径一致,
    /// roomId 跨平台并不唯一,必须带上 liveType 才能区分(否则会跨平台串房)。
    public var id: String { "\(liveType.rawValue)-\(roomId)" }
    public let userName: String
    public let roomTitle: String
    public let roomCover: String
    public let userHeadImg: String
    public let liveType: LiveType
    public var liveState: String?
    public let userId: String
    public let roomId: String
    public let liveWatchedCount: String?
    /// 收藏身份元数据及置顶状态的最后更新时间。仅用于收藏同步的
    /// 多设备合并(新者胜),**不参与** `liveState` 同步,也不参与
    /// `==`/`hash`(身份相等口径仍是 liveType+roomId)。旧 JSON / 非收藏来源缺该字段时解码为 nil。
    public var identityUpdatedAt: Date?
    /// 置顶时间，取消置顶及旧版收藏为 nil。取消操作仍更新 identityUpdatedAt。
    public var pinnedAt: Date? = nil
    /// 持久化内容归类，用于在插件未安装或已卸载时区分直播与影视/短剧收藏。
    /// 不参与 `==`/`hash`；旧本地 JSON、旧备份或旧版 CloudKit 记录缺省解码为 nil。
    public var contentCategory: FavoriteContentCategory? = nil
    /// 竖版海报可选展示元数据（非破坏性扩展；不参与 `==`/`hash` 与 CloudKit 同步）。
    public var badgeText: String? = nil
    public var episodeSummary: String? = nil
    public var rating: String? = nil
    public var year: String? = nil
    public var isCompleted: Bool? = nil

    public init(
        userName: String,
        roomTitle: String,
        roomCover: String,
        userHeadImg: String,
        liveType: LiveType,
        liveState: String?,
        userId: String,
        roomId: String,
        liveWatchedCount: String?,
        identityUpdatedAt: Date? = nil,
        pinnedAt: Date? = nil,
        contentCategory: FavoriteContentCategory? = nil,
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
        self.liveType = liveType
        self.liveState = liveState
        self.userId = userId
        self.roomId = roomId
        self.liveWatchedCount = liveWatchedCount
        self.identityUpdatedAt = identityUpdatedAt
        self.pinnedAt = pinnedAt
        self.contentCategory = contentCategory
        self.badgeText = badgeText
        self.episodeSummary = episodeSummary
        self.rating = rating
        self.year = year
        self.isCompleted = isCompleted
    }

    private enum CodingKeys: String, CodingKey {
        case userName
        case roomTitle
        case roomCover
        case userHeadImg
        case liveType
        case liveState
        case userId
        case roomId
        case liveWatchedCount
        case identityUpdatedAt
        case pinnedAt
        case contentCategory
        case badgeText
        case episodeSummary
        case rating
        case year
        case isCompleted
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        userName = try container.decode(String.self, forKey: .userName)
        roomTitle = try container.decode(String.self, forKey: .roomTitle)
        roomCover = try container.decode(String.self, forKey: .roomCover)
        userHeadImg = try container.decode(String.self, forKey: .userHeadImg)
        liveType = try container.decode(LiveType.self, forKey: .liveType)
        liveState = try container.decodeIfPresent(String.self, forKey: .liveState)
        userId = try container.decode(String.self, forKey: .userId)
        roomId = try container.decode(String.self, forKey: .roomId)
        liveWatchedCount = try container.decodeIfPresent(String.self, forKey: .liveWatchedCount)
        identityUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .identityUpdatedAt)
        pinnedAt = try container.decodeIfPresent(Date.self, forKey: .pinnedAt)
        contentCategory = (try? container.decodeIfPresent(String.self, forKey: .contentCategory))
            .flatMap(FavoriteContentCategory.init(storageValue:))
        badgeText = try? container.decodeIfPresent(String.self, forKey: .badgeText)
        episodeSummary = try? container.decodeIfPresent(String.self, forKey: .episodeSummary)
        rating = try? container.decodeIfPresent(String.self, forKey: .rating)
        year = try? container.decodeIfPresent(String.self, forKey: .year)
        isCompleted = try? container.decodeIfPresent(Bool.self, forKey: .isCompleted)
    }

    public var description: String {
        return "\(userName)-\(roomTitle)-\(roomCover)-\(userHeadImg)-\(liveType)-\(liveState ?? "")-\(userId)-\(roomId)"
    }

    public static func ==(lhs: LiveModel, rhs: LiveModel) -> Bool {
        return lhs.liveType == rhs.liveType && lhs.roomId == rhs.roomId
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(liveType)
        hasher.combine(roomId)
    }
    
    public func liveStateFormat() -> String {
        switch LiveState(rawValue: liveState ?? "0") {
            case .close:
                return "已下播"
            case .live:
                return "正在直播"
            case .video:
                return "回放/轮播"
            case .unknow:
                return "未知状态"
            case .none:
                return "未知状态"
        }
    }
}

public struct LiveQualityModel: Codable, Sendable {
    public var cdn: String
    public var displayName: String?
    public var requestContext: [String: String]?
    public var qualitys: [LiveQualityDetail]
    
    init(
        cdn: String,
        displayName: String? = nil,
        requestContext: [String: String]? = nil,
        qualitys: [LiveQualityDetail]
    ) {
        self.cdn = cdn
        self.displayName = displayName
        self.requestContext = requestContext
        self.qualitys = qualitys
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cdn = try container.decode(String.self, forKey: .cdn)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        requestContext = try container.decodePlaybackContext(forKey: .requestContext)
        qualitys = try container.decode([LiveQualityDetail].self, forKey: .qualitys)
    }
}

public enum LivePlaybackStreamFormat: String, Codable, Sendable {
    case flv
    case hlsLive
    case hlsVod
    case dash
    case unknown
}

public enum LivePlaybackSelectionBehavior: String, Codable, Sendable {
    case direct
    case refreshOnSelect
}

public enum LivePlaybackLatencyMode: String, Codable, Sendable {
    case standard
    case lowLatency
}

public enum LivePlaybackVideoFraming: String, Codable, Sendable {
    case fit, fill

    /// Returns a live-video policy when the picture or presentation is portrait.
    /// A nil result leaves the host's normal window and landscape controls in charge.
    public static func resolve(aspectRatio: Double?, portraitPresentation: Bool, hint: Self?) -> Self? {
        guard let ratio = aspectRatio, ratio.isFinite, ratio > 0 else {
            return portraitPresentation ? (hint ?? .fill) : nil
        }
        guard ratio < 1 else { return portraitPresentation ? .fit : nil }
        if ratio > 0.62 { return .fit }
        if portraitPresentation { return hint ?? .fill }
        return hint == .fit ? .fit : nil
    }
}

/// KSPlayer engine preference exposed to plugins without leaking concrete Swift types.
public enum LivePlaybackEngine: String, Codable, Sendable, Hashable {
    case mePlayer
    case avPlayer
    case unknown

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .unknown
    }
}

/// 画质锁原因（登录协议 v1 `playbackHints.authLimit.reason`）。
public enum LivePlaybackAuthLimitReason {
    /// 未登录拿不到该档：引导登录，登录后刷新播放信息。
    public static let loginRequired = "login_required"
    /// 已登录但需要会员：只展示提示，不切换。
    public static let membershipRequired = "membership_required"
}

/// 插件标记当前用户拿不到的画质档（仍给出可播放的降级 url）。
public struct LivePlaybackAuthLimit: Codable, Sendable, Equatable {
    public var reason: String
    /// 写给用户看的说明，例如「登录后可看原画」。
    public var message: String?

    public init(reason: String, message: String? = nil) {
        self.reason = reason
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case reason
        case message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // reason 缺失时按最常见的未登录处理；message 类型不对时忽略。
        let rawReason = (try? container.decode(String.self, forKey: .reason))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        reason = (rawReason?.isEmpty == false ? rawReason : nil) ?? LivePlaybackAuthLimitReason.loginRequired
        let rawMessage = (try? container.decode(String.self, forKey: .message))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        message = rawMessage?.isEmpty == false ? rawMessage : nil
    }

    public var requiresLogin: Bool {
        reason == LivePlaybackAuthLimitReason.loginRequired
    }
}

public struct LivePlaybackHints: Codable, Equatable, Sendable {
    /// 描述流本身的格式/语义，资源侧不需要知道宿主有哪些播放器。
    public var streamFormat: LivePlaybackStreamFormat?
    /// 标准或低延迟播放语义。未提供时宿主才允许按 URL 特征推断。
    public var latencyMode: LivePlaybackLatencyMode?
    /// 插件建议的 KSPlayer 内核顺序；宿主会过滤与流格式不兼容的项。
    public var preferredEngines: [LivePlaybackEngine]?
    /// Suggested framing for a portrait live picture. A fill hint applies only in portrait presentation.
    public var videoFraming: LivePlaybackVideoFraming?
    /// 插件明确声明直播/点播语义；未提供时由 streamFormat 推断。
    public var isLive: Bool?
    /// 流需要自定义分片/加载管线时置 true，由宿主映射到合适的播放器能力。
    public var requiresCustomSegmentLoader: Bool?
    /// 用户选中该项时是否需要重新请求真实播放地址。
    public var selectionBehavior: LivePlaybackSelectionBehavior?
    /// 开播后需要跳转到的初始时间点（秒），用于回放/轮播类切片流。
    public var startPositionSeconds: Double?
    /// 当前用户拿不到该档画质时由插件标记；宿主据此显示锁并在自动选择时跳过。
    public var authLimit: LivePlaybackAuthLimit?
    /// Declarative segment byte restoration; invalid parameters reject playback JSON.
    public var mediaTransform: LiveMediaTransform?
    public var width: Int?
    public var height: Int?
    public var resolution: String?

    public init(
        streamFormat: LivePlaybackStreamFormat? = nil,
        latencyMode: LivePlaybackLatencyMode? = nil,
        preferredEngines: [LivePlaybackEngine]? = nil,
        videoFraming: LivePlaybackVideoFraming? = nil,
        isLive: Bool? = nil,
        requiresCustomSegmentLoader: Bool? = nil,
        selectionBehavior: LivePlaybackSelectionBehavior? = nil,
        startPositionSeconds: Double? = nil,
        authLimit: LivePlaybackAuthLimit? = nil,
        mediaTransform: LiveMediaTransform? = nil,
        width: Int? = nil,
        height: Int? = nil,
        resolution: String? = nil
    ) {
        self.streamFormat = streamFormat
        self.latencyMode = latencyMode
        self.preferredEngines = preferredEngines
        self.videoFraming = videoFraming
        self.isLive = isLive
        self.requiresCustomSegmentLoader = requiresCustomSegmentLoader
        self.selectionBehavior = selectionBehavior
        self.startPositionSeconds = startPositionSeconds
        self.authLimit = authLimit
        self.mediaTransform = mediaTransform
        self.width = width
        self.height = height
        self.resolution = resolution
    }

    private enum CodingKeys: String, CodingKey {
        case streamFormat
        case latencyMode
        case preferredEngines
        case videoFraming
        case isLive
        case requiresCustomSegmentLoader
        case selectionBehavior
        case startPositionSeconds
        case authLimit
        case mediaTransform
        case width, height, resolution
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Plugin hints are advisory. Unknown future values must not reject the
        // entire playback response; the resolver will infer any missing field.
        streamFormat = try? container.decode(LivePlaybackStreamFormat.self, forKey: .streamFormat)
        latencyMode = try? container.decode(LivePlaybackLatencyMode.self, forKey: .latencyMode)
        preferredEngines = try? container.decode([LivePlaybackEngine].self, forKey: .preferredEngines)
        videoFraming = try? container.decode(LivePlaybackVideoFraming.self, forKey: .videoFraming)
        isLive = try? container.decode(Bool.self, forKey: .isLive)
        requiresCustomSegmentLoader = try? container.decode(Bool.self, forKey: .requiresCustomSegmentLoader)
        selectionBehavior = try? container.decode(LivePlaybackSelectionBehavior.self, forKey: .selectionBehavior)
        startPositionSeconds = try? container.decode(Double.self, forKey: .startPositionSeconds)
        authLimit = try? container.decode(LivePlaybackAuthLimit.self, forKey: .authLimit)
        width = container.decodeVideoDimension(forKey: .width)
        height = container.decodeVideoDimension(forKey: .height)
        resolution = container.decodeResolutionString(forKey: .resolution)
        // Unlike advisory hints, restoration is required to produce playable bytes.
        // Never silently ignore an invalid configuration or include wire key material in errors.
        do {
            mediaTransform = try container.decodeIfPresent(LiveMediaTransform.self, forKey: .mediaTransform)
        } catch let error as LiveMediaTransformError {
            throw error
        } catch {
            throw LiveMediaTransformError.invalidConfiguration
        }
    }
}

public struct LiveQualityDetail: Codable, Equatable, Sendable {
    public var roomId: String
    public var title: String
    /// 资源侧用于标识清晰度或重取流参数的通用数值。
    public var qn: Int
    public var url: String
    public var liveCodeType: LiveCodeType
    public var liveType: LiveType
    /// 播放该线路时建议使用的 User-Agent（可选，缺省由宿主兜底）
    public var userAgent: String?
    /// 播放该线路时建议附带的请求头（可选）
    public var headers: [String: String]?
    /// 重新取流或切换线路时透传给资源侧的通用上下文。
    public var requestContext: [String: String]?
    /// 资源侧声明的流特性/能力需求，宿主据此映射播放计划。
    public var playbackHints: LivePlaybackHints?
    /// 资源侧声明的解密要求；缺省时按未加密流处理。
    public var decryption: LivePlaybackDecryption? = nil
    /// Optional companion audio on the same on-demand timeline and content key.
    public var audioUrl: String? = nil
    public var audioUserAgent: String? = nil
    /// Independent audio request headers; main-stream credentials are not inherited.
    public var audioHeaders: [String: String]? = nil
    /// Advisory dimensions of this rendition. A complete pair or a resolution string can describe it.
    public var width: Int?
    public var height: Int?
    public var resolution: String?
}

extension LiveQualityDetail {
    private enum CodingKeys: String, CodingKey {
        case roomId, title, qn, url, liveCodeType, liveType
        case userAgent, headers, requestContext, playbackHints, decryption
        case audioUrl, audioUserAgent, audioHeaders
        case width, height, resolution
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        roomId = try container.decode(String.self, forKey: .roomId)
        title = try container.decode(String.self, forKey: .title)
        qn = try container.decode(Int.self, forKey: .qn)
        url = try container.decode(String.self, forKey: .url)
        liveCodeType = try container.decode(LiveCodeType.self, forKey: .liveCodeType)
        liveType = try container.decode(LiveType.self, forKey: .liveType)
        userAgent = try container.decodeIfPresent(String.self, forKey: .userAgent)
        headers = try container.decodeIfPresent([String: String].self, forKey: .headers)
        requestContext = try container.decodePlaybackContext(forKey: .requestContext)
        playbackHints = try container.decodeIfPresent(LivePlaybackHints.self, forKey: .playbackHints)
        decryption = try container.decodeIfPresent(LivePlaybackDecryption.self, forKey: .decryption)
        width = container.decodeVideoDimension(forKey: .width)
        height = container.decodeVideoDimension(forKey: .height)
        resolution = container.decodeResolutionString(forKey: .resolution)
        do {
            audioUrl = try container.decodeIfPresent(String.self, forKey: .audioUrl)
            audioUserAgent = try container.decodeIfPresent(String.self, forKey: .audioUserAgent)
            audioHeaders = try container.decodeIfPresent([String: String].self, forKey: .audioHeaders)
        } catch {
            // Decoder errors may contain signed addresses or header values.
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Invalid companion audio declaration."
            ))
        }
    }
}

private extension KeyedDecodingContainer {
    func decodePlaybackContext(forKey key: Key) throws -> [String: String]? {
        try decodeIfPresent([String: PlaybackContextValue].self, forKey: key)?.compactMapValues(\.value)
    }

    func decodeVideoDimension(forKey key: Key) -> Int? {
        LiveVideoResolution.validDimension(decodeLossyIntIfPresent(forKey: key))
    }

    func decodeResolutionString(forKey key: Key) -> String? {
        guard let text = try? decode(String.self, forKey: key), LiveVideoResolution(text) != nil else { return nil }
        return text
    }
}

private struct PlaybackContextValue: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        // All existing context strings round-trip verbatim, including opaque refresh parameters.
        if let text = try? container.decode(String.self) {
            value = text
            return
        }
        switch decoder.codingPath.last?.stringValue {
        case "width", "height":
            value = LiveVideoResolution.validDimension(try? container.decode(Int.self)).map(String.init)
        case "resolution":
            value = nil
        default:
            value = try container.decode(String.self)
        }
    }
}

public struct LiveCategoryModel: Codable, Sendable {
    /// 资源侧分类 ID，宿主仅透传。
    public var id: String
    /// 资源侧父分类 ID，宿主仅透传。
    public var parentId: String
    public let title: String
    public let icon: String
    /// 资源侧分类附加参数，宿主仅透传。
    public var biz: String?
    
    init(id: String, parentId: String, title: String, icon: String, biz: String? = "") {
        self.id = id
        self.parentId = parentId
        self.title = title
        self.icon = icon
        self.biz = biz
    }
}

public struct LiveMainListModel: Codable {
    public let id: String
    public let title: String
    public let icon: String
    /// 资源侧分类附加参数，宿主仅透传。
    public let biz: String?
    public var subList: [LiveCategoryModel]
    
    init(id: String, title: String, icon: String, biz: String? = "", subList: [LiveCategoryModel]) {
        self.id = id
        self.title = title
        self.icon = icon
        self.biz = biz
        self.subList = subList
    }
}

public struct LiveType: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init?(rawValue: String) {
        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        self.rawValue = normalized
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let stringValue = try? container.decode(String.self),
           let liveType = LiveType(rawValue: stringValue) {
            self = liveType
            return
        }
        if let intValue = try? container.decode(Int.self),
           let liveType = LiveType(rawValue: String(intValue)) {
            self = liveType
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "LiveType must be a non-empty string or integer."
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    public static let placeholder: LiveType = .init(rawValue: "__placeholder__")!
}

public enum LiveState: String, Codable, Sendable {
    case close = "0", //关播
         live = "1", //直播中
         video = "2", //录播、轮播
         unknow = "3" //未知
}

public enum LiveCodeType: String, Codable, Sendable {
    case flv = "flv",
         hls = "m3u8"
}
