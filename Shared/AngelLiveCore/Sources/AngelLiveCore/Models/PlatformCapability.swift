//
//  PlatformCapability.swift
//  AngelLiveCore
//
//  Created by Claude on 2026/2/25.
//

import Foundation
import os

// MARK: - 平台功能枚举

public enum PlatformFeature: String, CaseIterable, Sendable {
    case categories    // 分类列表
    case rooms         // 房间列表
    case playback      // 获取播放地址
    case search        // 搜索
    case roomDetail    // 主播详情
    case liveState     // 直播状态
    case shareResolve  // 分享码解析
    case danmaku       // 弹幕
    case homeFeed      // 首页内容
    case vod

    public var displayName: String {
        switch self {
        case .categories:   return "分类列表"
        case .rooms:        return "房间列表"
        case .playback:     return "获取播放地址"
        case .search:       return "搜索"
        case .roomDetail:   return "主播详情"
        case .liveState:    return "直播状态"
        case .shareResolve: return "分享码解析"
        case .danmaku:      return "弹幕"
        case .homeFeed:     return "首页内容"
        case .vod:          return "点播"
        }
    }

    public var iconName: String {
        switch self {
        case .categories:   return "square.grid.2x2"
        case .rooms:        return "list.bullet"
        case .playback:     return "play.circle"
        case .search:       return "magnifyingglass"
        case .roomDetail:   return "person.text.rectangle"
        case .liveState:    return "dot.radiowaves.left.and.right"
        case .shareResolve: return "link"
        case .danmaku:      return "text.bubble"
        case .homeFeed:     return "house"
        case .vod:          return "film"
        }
    }
}

// MARK: - 功能可用性状态

public enum FeatureStatus: Sendable {
    case available
    case partial(String)
    case unavailable

    public var isSupported: Bool {
        switch self {
        case .available, .partial:
            true
        case .unavailable:
            false
        }
    }
}

// MARK: - 功能登录要求

/// manifest `capabilities.<feature>.auth` 声明的登录要求（登录协议 v1）。
public enum FeatureAuthLevel: String, Sendable, Equatable {
    /// 不登录不能用
    case required
    /// 不登录能用，登录后更好（画质、稳定性、特定房间）
    case enhances
    /// 与登录无关 / 未声明
    case none

    /// 能力面板徽标文案；`none` 不显示徽标。
    public var badgeTitle: String? {
        switch self {
        case .required: "需登录"
        case .enhances: "登录增强"
        case .none: nil
        }
    }
}

public struct FeatureAuthRequirement: Sendable, Equatable {
    public let level: FeatureAuthLevel
    /// 写给用户看的登录前后差别说明。
    public let reason: String?

    public init(level: FeatureAuthLevel, reason: String?) {
        self.level = level
        self.reason = reason
    }

    public static let none = FeatureAuthRequirement(level: .none, reason: nil)
}

// MARK: - 平台功能可用性配置

public enum PlatformCapability {
    private struct Revision: Equatable, Sendable {
        let state = LiveParsePlugins.shared.currentStateRevision
        let storage = LiveParsePluginStorage.currentMutationRevision
    }

    private struct Cache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
        private struct Snapshot: Sendable {
            var revision: Revision?
            var generation: UInt64 = 0
            var values: [Key: Value] = [:]
        }

        // Only in-memory values are locked. Disk reads and parsing happen outside
        // the critical section and a stale read cannot repopulate a cleared cache.
        private let storage = OSAllocatedUnfairLock(initialState: Snapshot())

        func value(for key: Key, load: () -> Value) -> Value {
            while true {
                let revision = Revision()
                let (cached, generation, previousRevision) = storage.withLock {
                    ($0.revision == revision ? $0.values[key] : nil, $0.generation, $0.revision)
                }
                if let cached { return cached }
                let value = load()
                guard revision == Revision() else { continue }
                let current = storage.withLock {
                    guard generation == $0.generation,
                          $0.revision == previousRevision || $0.revision == revision else { return false }
                    if $0.revision != revision {
                        $0.values.removeAll(keepingCapacity: true)
                        $0.revision = revision
                    }
                    $0.values[key] = .some(value)
                    return true
                }
                if current, revision == Revision() { return value }
            }
        }

        func clear() {
            storage.withLock {
                $0.generation &+= 1
                $0.values.removeAll()
            }
        }
    }

    private struct ManifestData: Sendable {
        let manifest: LiveParsePluginManifest?
        let capabilities: [PlatformFeature: FeatureStatus]?
        let auth: [PlatformFeature: FeatureAuthRequirement]
    }

    private struct SelectedFeatures: Sendable {
        let declarations: [PlatformFeature]?
        let vod: FeatureStatus
    }

    private struct LegacyFeatures: Sendable {
        let features: [(PlatformFeature, FeatureStatus)]
        let auth: [PlatformFeature: FeatureAuthRequirement]
    }

    private static let manifestCache = Cache<URL, ManifestData?>()
    private static let platformCache = Cache<LiveType, String?>()
    private static let selectedCache = Cache<String, SelectedFeatures>()
    private static let legacyCache = Cache<String, LegacyFeatures>()

    private static let featureFunctionNames: [(PlatformFeature, [String])] = [
        (.categories, ["getCategories", "getCategoryList"]),
        (.rooms, ["getRooms", "getRoomList"]),
        (.playback, ["getPlayback", "getPlayArgs"]),
        (.search, ["search", "searchRooms"]),
        (.roomDetail, ["getRoomDetail", "getLiveLastestInfo"]),
        (.liveState, ["getLiveState"]),
        (.shareResolve, ["resolveShare", "getRoomInfoFromShareCode"]),
        (.danmaku, ["getDanmaku", "getDanmukuArgs"]),
        (.homeFeed, ["getHomeFeed"])
    ]

    /// 宿主播放列表平台的固定能力；弹幕、分享解析与首页不提供。
    private static let playlistFeatures: Set<PlatformFeature> = [
        .categories, .rooms, .playback, .search, .roomDetail, .liveState
    ]
    private static let directStreamFeatures: Set<PlatformFeature> = [
        .categories, .rooms, .playback, .search, .roomDetail, .liveState
    ]

    // The native catalog can change independently of the plugin revision.
    static func nativeFeatures(for liveType: LiveType, bookmarks: StreamBookmarkService = .shared) -> Set<PlatformFeature>? {
        if DirectStreamPlatformIdentity.isDirectStream(liveType) {
            return bookmarks.currentBookmarksSnapshot().isEmpty ? [] : directStreamFeatures
        }
        if PlaylistPlatformIdentity.isPlaylist(liveType) {
            return PlaylistInstanceStore.shared.instance(for: liveType) == nil ? [] : playlistFeatures
        }
        return nil
    }

    public static func features(for liveType: LiveType) -> [(PlatformFeature, FeatureStatus)] {
        if let features = nativeFeatures(for: liveType) {
            return PlatformFeature.allCases.map { feature in
                (feature, features.contains(feature) ? .available : .unavailable)
            }
        }

        return legacyFeatures(for: liveType) + [(.vod, vodStatus(for: liveType))]
    }

    private static func pluginID(for liveType: LiveType) -> String? {
        platformCache.value(for: liveType) { SandboxPluginCatalog.platform(for: liveType)?.pluginId }
    }

    private static func vodStatus(for liveType: LiveType) -> FeatureStatus {
        guard let id = pluginID(for: liveType) else { return .unavailable }
        return selectedFeatures(pluginID: id).vod
    }

    private static func selectedFeatures(pluginID: String) -> SelectedFeatures {
        selectedCache.value(for: pluginID) {
            guard let plugin = try? LiveParsePlugins.shared.resolveManifest(pluginId: pluginID) else {
                return SelectedFeatures(declarations: nil, vod: .unavailable)
            }
            let declarations = selectedCapabilities(manifestURL: plugin.manifestURL).map { capabilities in
                PlatformFeature.allCases.filter { capabilities[$0]?.isSupported == true }
            }
            return SelectedFeatures(declarations: declarations, vod: VodPluginPolicy.status(
                manifest: plugin.manifest, manifestURL: plugin.manifestURL
            ))
        }
    }

    private static func legacyFeatures(for liveType: LiveType) -> [(PlatformFeature, FeatureStatus)] {
        guard let id = pluginID(for: liveType) else {
            return featureFunctionNames.map { ($0.0, .unavailable) }
        }
        return sandboxFeatures(pluginID: id).features
    }

    public static func status(for feature: PlatformFeature, liveType: LiveType) -> FeatureStatus {
        if let features = nativeFeatures(for: liveType) {
            return features.contains(feature) ? .available : .unavailable
        }
        if feature == .vod { return vodStatus(for: liveType) }
        return legacyFeatures(for: liveType).first { $0.0 == feature }?.1 ?? .unavailable
    }

    public static func supports(_ feature: PlatformFeature, for liveType: LiveType) -> Bool {
        status(for: feature, liveType: liveType).isSupported
    }

    /// Explicit capabilities of the same version used by the runtime.
    public static func selectedVersionSupports(_ feature: PlatformFeature, pluginId: String) -> Bool {
        selectedFeatures(pluginID: pluginId).declarations?.contains(feature) == true
    }

    static func selectedStatus(_ feature: PlatformFeature, manifestURL: URL?) -> FeatureStatus {
        selectedCapabilities(manifestURL: manifestURL)?[feature] ?? .unavailable
    }

    private static func selectedCapabilities(manifestURL: URL?) -> [PlatformFeature: FeatureStatus]? {
        guard let manifestURL else { return nil }
        return manifestData(at: manifestURL)?.capabilities
    }

    /// Explicit manifest declarations only; older script-inferred capabilities
    /// are intentionally absent from descriptive management UI.
    public static func declaredFeatures(forPluginId pluginId: String) -> [PlatformFeature]? {
        selectedFeatures(pluginID: pluginId).declarations
    }

    static func declaredFeatures(from manifestData: Data) -> [PlatformFeature]? {
        guard let capabilities = parseCapabilities(from: manifestData) else { return nil }
        return PlatformFeature.allCases.filter { capabilities[$0]?.isSupported == true }
    }

    /// 功能的登录要求（manifest `capabilities.<feature>.auth`），未声明时为 `.none`。
    public static func auth(
        for feature: PlatformFeature,
        liveType: LiveType
    ) -> (level: FeatureAuthLevel, reason: String?) {
        let requirement = authRequirements(for: liveType)[feature] ?? .none
        return (requirement.level, requirement.reason)
    }

    private static func authRequirements(for liveType: LiveType) -> [PlatformFeature: FeatureAuthRequirement] {
        if nativeFeatures(for: liveType) != nil { return [:] }
        guard let id = pluginID(for: liveType) else { return [:] }
        return sandboxFeatures(pluginID: id).auth
    }

    /// 清除缓存，在插件 reload 后调用
    public static func invalidateCache() {
        manifestCache.clear()
        platformCache.clear()
        selectedCache.clear()
        legacyCache.clear()
    }

    private static func manifestData(at url: URL) -> ManifestData? {
        manifestCache.value(for: url) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            let raw = rawCapabilities(from: data)
            return ManifestData(
                manifest: try? JSONDecoder().decode(LiveParsePluginManifest.self, from: data),
                capabilities: parseCapabilities(raw),
                auth: parseAuthRequirements(raw)
            )
        }
    }

    /// Keep the legacy sandbox-only lookup distinct from runtime version selection.
    /// Prefer the newest explicit capabilities. Only older plugins require script scanning.
    private static func sandboxFeatures(pluginID: String) -> LegacyFeatures {
        legacyCache.value(for: pluginID) {
            let directories = LiveParsePlugins.shared.storage.listInstalledVersions(pluginId: pluginID)
            var best: (version: String, data: ManifestData)?
            var scripts: [(version: String, url: URL)] = []
            for directory in directories {
                guard let data = manifestData(at: directory.appendingPathComponent("manifest.json")),
                      let manifest = data.manifest, manifest.pluginId == pluginID else { continue }
                if data.capabilities != nil {
                    if best.map({ semverCompare($0.version, manifest.version) < 0 }) ?? true {
                        best = (manifest.version, data)
                    }
                } else {
                    scripts.append((manifest.version, directory.appendingPathComponent(manifest.entry)))
                }
            }
            if let data = best?.data, let capabilities = data.capabilities {
                let features = PlatformFeature.allCases.filter { $0 != .vod }.map { feature in
                    (feature, capabilities[feature] ?? .unavailable)
                }
                return LegacyFeatures(features: features, auth: data.auth)
            }
            let candidate = scripts.filter { FileManager.default.fileExists(atPath: $0.url.path) }
                .max { semverCompare($0.version, $1.version) < 0 }
            let script = candidate.flatMap { try? String(contentsOf: $0.url, encoding: .utf8) }
            let features = featureFunctionNames.map { feature, names -> (PlatformFeature, FeatureStatus) in
                let supported = script.map { source in names.contains { containsFunction(named: $0, in: source) } }
                return (feature, supported == true ? .available : .unavailable)
            }
            return LegacyFeatures(features: features, auth: [:])
        }
    }

    private static func rawCapabilities(from data: Data) -> [String: Any]? {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["capabilities"] as? [String: Any]
    }

    static func parseCapabilities(from data: Data) -> [PlatformFeature: FeatureStatus]? {
        parseCapabilities(rawCapabilities(from: data))
    }

    private static func parseCapabilities(_ rawCapabilities: [String: Any]?) -> [PlatformFeature: FeatureStatus]? {
        guard let rawCapabilities else { return nil }
        var result: [PlatformFeature: FeatureStatus] = [:]
        for feature in PlatformFeature.allCases {
            guard let rawValue = rawCapabilities[feature.rawValue],
                  let status = parseFeatureStatus(rawValue) else {
                continue
            }
            result[feature] = status
        }

        return result.isEmpty ? nil : result
    }

    /// 解析 `capabilities.<feature>.auth`（required / enhances / none，大小写不敏感）及其 `reason`。
    /// 未声明或取值无法识别的功能不出现在结果中，调用方按 `.none` 处理。
    static func parseAuthRequirements(from data: Data) -> [PlatformFeature: FeatureAuthRequirement] {
        parseAuthRequirements(rawCapabilities(from: data))
    }

    private static func parseAuthRequirements(_ rawCapabilities: [String: Any]?) -> [PlatformFeature: FeatureAuthRequirement] {
        guard let rawCapabilities else { return [:] }
        var result: [PlatformFeature: FeatureAuthRequirement] = [:]
        for feature in PlatformFeature.allCases {
            guard let dictionary = rawCapabilities[feature.rawValue] as? [String: Any],
                  let rawAuth = dictionary["auth"] as? String else {
                continue
            }
            let level: FeatureAuthLevel
            switch rawAuth.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "required": level = .required
            case "enhances": level = .enhances
            default: continue
            }
            let reason = (dictionary["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            result[feature] = FeatureAuthRequirement(
                level: level,
                reason: reason?.isEmpty == false ? reason : nil
            )
        }
        return result
    }

    private static func parseFeatureStatus(_ raw: Any) -> FeatureStatus? {
        if let status = raw as? String {
            return mapFeatureStatus(status: status, reason: nil)
        }
        if let dictionary = raw as? [String: Any] {
            guard let status = dictionary["status"] as? String else { return nil }
            let reason = dictionary["reason"] as? String
            return mapFeatureStatus(status: status, reason: reason)
        }
        return nil
    }

    private static func mapFeatureStatus(status: String, reason: String?) -> FeatureStatus? {
        switch status.lowercased() {
        case "available":
            return .available
        case "partial":
            let normalizedReason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .partial((normalizedReason?.isEmpty == false ? normalizedReason : "部分可用") ?? "部分可用")
        case "unavailable":
            return .unavailable
        default:
            return nil
        }
    }

    static func containsFunction(named name: String, in script: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let patterns = [
            "\\b\(escaped)\\s*\\(",
            "\\b\(escaped)\\s*:",
            "[\"']\(escaped)[\"']\\s*:"
        ]

        let searchRange = NSRange(script.startIndex..<script.endIndex, in: script)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            if regex.firstMatch(in: script, options: [], range: searchRange) != nil {
                return true
            }
        }
        return false
    }

}
