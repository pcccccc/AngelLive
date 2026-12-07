import Foundation
import os

public struct LiveParseJSPlatform: Hashable, Codable, Sendable {
    public let pluginId: String
    public let liveTypes: [LiveType]
    public let platformName: String?
    public let platformDescription: String?
    public let shareResolve: ManifestShareResolve?
    public let nativeStream: ManifestNativeStream?
    public let hostBehavior: ManifestHostBehavior?
    public let sessionMigration: ManifestSessionMigration?

    public init(
        pluginId: String,
        liveTypes: [LiveType],
        platformName: String? = nil,
        platformDescription: String? = nil,
        shareResolve: ManifestShareResolve? = nil,
        nativeStream: ManifestNativeStream? = nil,
        hostBehavior: ManifestHostBehavior? = nil,
        sessionMigration: ManifestSessionMigration? = nil
    ) {
        self.pluginId = pluginId
        self.liveTypes = liveTypes
        self.platformName = platformName
        self.platformDescription = platformDescription
        self.shareResolve = shareResolve
        self.nativeStream = nativeStream
        self.hostBehavior = hostBehavior
        self.sessionMigration = sessionMigration
    }

    /// 兼容旧调用：取首个 liveType 作为主类型。
    public var liveType: LiveType {
        liveTypes.first ?? LiveType(rawValue: pluginId) ?? .placeholder
    }

    public var displayName: String {
        let normalized = platformName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return normalized.isEmpty ? pluginId : normalized
    }
}

public struct LiveParseJSPlatformInfo: Codable, Sendable {
    public let platform: LiveParseJSPlatform
    public let pluginId: String
    public let liveType: LiveType
    public let liveTypes: [LiveType]
    public let displayName: String
    public let platformDescription: String?
}

public enum LiveParseJSPlatformManager {
    private struct ManifestCandidate: Sendable {
        let platform: LiveParseJSPlatform
        let version: String
        let sourcePriority: Int
    }

    private struct PlatformRegistry: Sendable {
        let platforms: [LiveParseJSPlatform]
        let byLiveType: [LiveType: LiveParseJSPlatform]
        let byPluginId: [String: LiveParseJSPlatform]
    }

    private struct RegistryKey: Equatable, Sendable {
        let pluginsRootPath: String
        let bundlePath: String
        let revision: UInt64
        let playlists: [PlaylistInstance]
    }

    // Locks own only in-memory snapshots. Manifest enumeration runs outside them.
    private static let builtInCandidates = OSAllocatedUnfairLock(initialState: [String: [ManifestCandidate]]())
    private static let registryCache = OSAllocatedUnfairLock(initialState: Optional<(RegistryKey, PlatformRegistry)>.none)

    /// 按产品展示顺序返回可用平台（由插件 manifest 动态发现，不再写死平台枚举列表）。
    public static var availablePlatforms: [LiveParseJSPlatform] {
        registry().platforms
    }

    public static func availablePlatformInfos() -> [LiveParseJSPlatformInfo] {
        availablePlatforms.map {
            LiveParseJSPlatformInfo(
                platform: $0,
                pluginId: $0.pluginId,
                liveType: $0.liveType,
                liveTypes: $0.liveTypes,
                displayName: $0.displayName,
                platformDescription: $0.platformDescription
            )
        }
    }

    public static func platform(for liveType: LiveType) -> LiveParseJSPlatform? {
        registry().byLiveType[liveType]
    }

    /// A caller-owned batch lookup; unlike repeated platform(for:), this discovers manifests once.
    static func platformSnapshot() -> [LiveType: LiveParseJSPlatform] {
        registry().byLiveType
    }

    public static func platform(forPluginId pluginId: String) -> LiveParseJSPlatform? {
        registry().byPluginId[pluginId]
    }

    public static func isAvailable(_ platform: LiveParseJSPlatform) -> Bool {
        registry().byPluginId[platform.pluginId] != nil
    }

    public static func reloadPlatformRegistry() {
        LiveParsePluginStorage.bumpMutationRevision()
    }

    /// 把外部传入的 siteId 解析成 LiveType：
    /// 1) pluginId 精确匹配;
    /// 2) LiveType.rawValue 精确匹配且仍有平台支持;
    /// 3) 旧 pluginId(manifest sessionMigration.legacyPluginIds)兜底,
    ///    用于兼容 SimpleLive 早期备份和 tvOS Bonjour /sync/follow payload。
    ///
    /// 解析失败返回 nil(平台未安装/被禁用/格式不对)。
    public static func liveType(forSiteId siteId: String?) -> LiveType? {
        let normalized = siteId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty else { return nil }

        if let platform = platform(forPluginId: normalized) {
            return platform.liveType
        }

        if let liveType = LiveType(rawValue: normalized),
           platform(for: liveType) != nil {
            return liveType
        }

        return availablePlatforms.first { platform in
            platform.sessionMigration?.legacyPluginIds?.contains(normalized) == true
        }?.liveType
    }

    // MARK: - Plugin API (v2 method names, with v1 fallback)

    public static func getCategoryList(
        platform: LiveParseJSPlatform,
        context: [String: Any] = [:]
    ) async throws -> [LiveMainListModel] {
        try await callWithFallback(
            platform: platform,
            function: "getCategories",
            fallback: "getCategoryList",
            payload: context
        )
    }

    public static func getRoomList(
        platform: LiveParseJSPlatform,
        id: String,
        parentId: String?,
        page: Int,
        context: [String: Any] = [:]
    ) async throws -> [LiveModel] {
        let rooms: [PluginRoomDTO] = try await callWithFallback(
            platform: platform,
            function: "getRooms",
            fallback: "getRoomList",
            payload: mergePayload(context, [
                "id": id,
                "parentId": parentId,
                "page": page
            ])
        )
        return rooms.map { $0.toLiveModel(liveType: platform.liveType) }
    }

    public static func getPlayArgs(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        context: [String: Any] = [:]
    ) async throws -> [LiveQualityModel] {
        try await getPlayArgs(
            platform: platform, roomId: roomId, userId: userId,
            context: context, pluginManager: LiveParsePlugins.shared
        )
    }

    static func getPlayArgs(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        context: [String: Any],
        pluginManager: LiveParsePluginManager,
        sessionManager: PlatformSessionManager? = nil
    ) async throws -> [LiveQualityModel] {
        try await getPlaybackWithCredentialRenewal(
            platform: platform,
            payload: mergePayload(context, ["roomId": roomId, "userId": userId]),
            pluginManager: pluginManager,
            sessionManager: sessionManager
        )
    }

    /// 切换清晰度/CDN 时获取指定清晰度的播放地址
    /// quality 字典可包含: rate(Int), cdn(String), lineSeq(Int), gear(Int) 等
    public static func getPlayArgsWithQuality(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        quality: [String: Any],
        context: [String: Any] = [:]
    ) async throws -> [LiveQualityModel] {
        try await getPlayArgsWithQuality(
            platform: platform, roomId: roomId, userId: userId, quality: quality,
            context: context, pluginManager: LiveParsePlugins.shared
        )
    }

    static func getPlayArgsWithQuality(
        platform: LiveParseJSPlatform, roomId: String, userId: String?,
        quality: [String: Any], context: [String: Any] = [:],
        pluginManager: LiveParsePluginManager, sessionManager: PlatformSessionManager? = nil
    ) async throws -> [LiveQualityModel] {
        try await getPlaybackWithCredentialRenewal(
            platform: platform,
            payload: mergePayload(mergePayload(context, quality), ["roomId": roomId, "userId": userId]),
            pluginManager: pluginManager,
            sessionManager: sessionManager
        )
    }

    private static func getPlaybackWithCredentialRenewal(
        platform: LiveParseJSPlatform, payload: [String: Any],
        pluginManager: LiveParsePluginManager, sessionManager: PlatformSessionManager?
    ) async throws -> [LiveQualityModel] {
        let linkedSession = pluginManager.cookieSessionManager(for: platform.pluginId, function: "getPlayback")
        let manager = linkedSession.map { sessionManager ?? $0 }
        await manager?.ensureHydratedToRuntime(pluginId: platform.pluginId)
        let revision = LiveParsePlatformSessionVault.revision(for: platform.pluginId)
        let initial: [LiveQualityModel] = try await callWithFallback(
            platform: platform, function: "getPlayback", fallback: "getPlayArgs",
            payload: payload, pluginManager: pluginManager
        )
        guard let manager, revision != "anonymous",
              LiveParsePlatformSessionVault.session(for: platform.pluginId)?.cookie.isEmpty == false,
              initial.contains(where: { line in
                  line.qualitys.contains { $0.playbackHints?.authLimit?.requiresLogin == true }
              }),
              await manager.renewSessionIfNeeded(
                  pluginId: platform.pluginId, rejectedVaultRevision: revision,
                  pluginManager: pluginManager, postMetadataNotification: false
              ) else { return initial }
        try Task.checkCancellation()
        return try await callWithFallback(
            platform: platform, function: "getPlayback", fallback: "getPlayArgs",
            payload: payload, pluginManager: pluginManager
        )
    }

    public static func refreshPlayback(
        platform: LiveParseJSPlatform,
        roomId: String,
        cdn: LiveQualityModel,
        quality: LiveQualityDetail
    ) async throws -> LiveQualityDetail {
        try await refreshPlayback(
            platform: platform, roomId: roomId, cdn: cdn, quality: quality,
            pluginManager: LiveParsePlugins.shared
        )
    }

    static func refreshPlayback(
        platform: LiveParseJSPlatform,
        roomId: String,
        cdn: LiveQualityModel,
        quality: LiveQualityDetail,
        pluginManager: LiveParsePluginManager
    ) async throws -> LiveQualityDetail {
        let cdnPayload = try encodePayload(cdn)
        let qualityPayload = try encodePayload(quality)
        return try await callDecodable(
            platform: platform,
            function: "refreshPlayback",
            payload: [
                "roomId": roomId,
                "cdn": cdnPayload,
                "quality": qualityPayload
            ],
            pluginManager: pluginManager
        )
    }

    public static func searchRooms(
        platform: LiveParseJSPlatform,
        keyword: String,
        page: Int,
        context: [String: Any] = [:]
    ) async throws -> [LiveModel] {
        let rooms: [PluginRoomDTO] = try await callWithFallback(
            platform: platform,
            function: "search",
            fallback: "searchRooms",
            payload: mergePayload(context, [
                "keyword": keyword,
                "page": page
            ])
        )
        return rooms.map { $0.toLiveModel(liveType: platform.liveType) }
    }

    public static func getLiveLastestInfo(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        context: [String: Any] = [:]
    ) async throws -> LiveModel {
        let room: PluginRoomDTO = try await callWithFallback(
            platform: platform,
            function: "getRoomDetail",
            fallback: "getLiveLastestInfo",
            payload: mergePayload(context, [
                "roomId": roomId,
                "userId": userId
            ])
        )
        return room.toLiveModel(liveType: platform.liveType)
    }

    public static func getLiveState(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        context: [String: Any] = [:]
    ) async throws -> LiveState {
        let result: PluginLiveStatePayload = try await callDecodable(
            platform: platform,
            function: "getLiveState",
            payload: mergePayload(context, [
                "roomId": roomId,
                "userId": userId
            ])
        )

        if let state = parseLiveState(result) {
            return state
        }

        throw LiveParseError.liveStateParseError("平台状态解析失败", "插件返回值无法映射为可识别直播状态")
    }

    public static func getRoomInfoFromShareCode(
        platform: LiveParseJSPlatform,
        shareCode: String,
        context: [String: Any] = [:]
    ) async throws -> LiveModel {
        let room: PluginRoomDTO = try await callWithFallback(
            platform: platform,
            function: "resolveShare",
            fallback: "getRoomInfoFromShareCode",
            payload: mergePayload(context, [
                "shareCode": shareCode
            ])
        )
        return room.toLiveModel(liveType: platform.liveType)
    }

    public static func getDanmakuPlan(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        context: [String: Any] = [:]
    ) async throws -> LiveParseDanmakuPlan {
        let result: LiveParseDanmakuPlan = try await callWithFallback(
            platform: platform,
            function: "getDanmaku",
            fallback: "getDanmukuArgs",
            payload: mergePayload(context, [
                "roomId": roomId,
                "userId": userId
            ])
        )
        guard result.usesPluginRuntimeDriver else {
            throw LiveParseError.danmuArgsParseError(
                "弹幕驱动不受支持",
                "插件 \(platform.pluginId) 未声明 runtime.driver = plugin_js_v1"
            )
        }
        return result
    }

    public static func getDanmukuArgs(
        platform: LiveParseJSPlatform,
        roomId: String,
        userId: String?,
        context: [String: Any] = [:]
    ) async throws -> ([String: String], [String: String]?) {
        let plan = try await getDanmakuPlan(
            platform: platform,
            roomId: roomId,
            userId: userId,
            context: context
        )
        return (plan.legacyParameters, plan.headers)
    }

    // MARK: - On-demand catalog

    public static func getVodWorks(
        platform: LiveParseJSPlatform, context: [String: Any] = [:]
    ) async throws -> [VodWork] {
        let response: VodWorksResponse = try await LiveParsePlugins.shared.callDecodable(
            pluginId: platform.pluginId, function: "getVodWorks", payload: context, sensitive: true
        )
        return response.normalized
    }

    public static func getVodDetail(
        platform: LiveParseJSPlatform, workId: String, context: [String: Any] = [:],
        fallbackTitle: String = "", fallbackPosterURL: String? = nil
    ) async throws -> VodWorkDetail {
        guard VodCatalog.hasIdentity(workId) else { throw VodCatalogError.missingIdentity }
        let response: VodDetailResponse = try await LiveParsePlugins.shared.callDecodable(
            pluginId: platform.pluginId, function: "getVodDetail",
            payload: mergePayload(context, ["workId": workId]), sensitive: true
        )
        return try response.normalized(pluginID: platform.pluginId, workID: workId,
                                       fallbackTitle: fallbackTitle, fallbackPosterURL: fallbackPosterURL)
    }

    public static func getVodPlayback(
        platform: LiveParseJSPlatform, workId: String, episode: VodEpisode,
        sourceId: String? = nil, context: [String: Any] = [:]
    ) async throws -> VodResolvedPlayback {
        guard VodCatalog.hasIdentity(workId), VodCatalog.hasIdentity(episode.episodeID) else {
            throw VodCatalogError.missingIdentity
        }
        var payload = mergePayload(context, ["workId": workId, "episodeId": episode.episodeID])
        payload["sourceId"] = sourceId
        let response: VodPlaybackResponse = try await LiveParsePlugins.shared.callDecodable(
            pluginId: platform.pluginId, function: "getVodPlayback", payload: payload, sensitive: true
        )
        return try response.normalized(workID: workId, episode: episode, liveType: platform.liveType, sourceID: sourceId)
    }

    // MARK: - Internal

    public static func callDecodable<ResultType: Decodable>(
        platform: LiveParseJSPlatform,
        function: String,
        payload: [String: Any] = [:]
    ) async throws -> ResultType {
        try await callDecodable(
            platform: platform, function: function, payload: payload, pluginManager: LiveParsePlugins.shared
        )
    }

    private static func callDecodable<ResultType: Decodable>(
        platform: LiveParseJSPlatform,
        function: String,
        payload: [String: Any],
        pluginManager: LiveParsePluginManager
    ) async throws -> ResultType {
        if let instanceID = PlaylistPlatformIdentity.instanceID(from: platform.pluginId) {
            return try await callPlaylist(instanceID: instanceID, function: function, payload: payload)
        }
        return try await pluginManager.callDecodable(
            pluginId: platform.pluginId,
            function: function,
            payload: payload
        )
    }

    /// 尝试调用 v2 方法名，如果插件未实现则回退到 v1 方法名
    private static func callWithFallback<ResultType: Decodable>(
        platform: LiveParseJSPlatform,
        function: String,
        fallback: String,
        payload: [String: Any] = [:],
        pluginManager: LiveParsePluginManager = LiveParsePlugins.shared
    ) async throws -> ResultType {
        if let instanceID = PlaylistPlatformIdentity.instanceID(from: platform.pluginId) {
            return try await callPlaylist(instanceID: instanceID, function: function, payload: payload)
        }
        do {
            let result: ResultType = try await pluginManager.callDecodable(
                pluginId: platform.pluginId,
                function: function,
                payload: payload
            )
            return result
        } catch let error as LiveParsePluginError {
            // 仅当函数不存在时回退，其他错误直接抛出
            if case .invalidReturnValue(let msg) = error, msg.contains("Missing function") {
                return try await pluginManager.callDecodable(
                    pluginId: platform.pluginId,
                    function: fallback,
                    payload: payload
                )
            }
            throw error
        }
    }

    /// 播放列表平台由宿主原生提供数据，返回与插件同构的 JSON，按同一类型解码。
    private static func callPlaylist<ResultType: Decodable>(
        instanceID: UUID,
        function: String,
        payload: [String: Any]
    ) async throws -> ResultType {
        let request = PlaylistPlatformRequest.make(function: function, payload: payload)
        let data = try await PlaylistPlatformService.shared.handle(request, instanceID: instanceID)
        do {
            return try JSONDecoder().decode(ResultType.self, from: data)
        } catch {
            throw LiveParseError.liveParseError("播放列表数据异常", "无法解析播放列表数据。")
        }
    }

    private static func mergePayload(_ base: [String: Any], _ extra: [String: Any?]) -> [String: Any] {
        var payload = base
        for (key, value) in extra {
            if let value {
                payload[key] = value
            }
        }
        return payload
    }

    private static func encodePayload<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LiveParsePluginError.invalidReturnValue("Failed to encode \(String(describing: T.self)) as plugin payload")
        }
        return object
    }

    private static func parseLiveState(_ payload: PluginLiveStatePayload) -> LiveState? {
        if let state = payload.liveState {
            return normalizeLiveState(state)
        }
        if let state = payload.stateNumber {
            return normalizeLiveState(String(state))
        }
        if let state = payload.rawState {
            return normalizeLiveState(state)
        }
        if let isLive = payload.isLive {
            return isLive ? .live : .close
        }
        return nil
    }

    private static func normalizeLiveState(_ raw: String) -> LiveState {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if ["1", "live", "on", "true", "yes", "streaming", "playing"].contains(normalized) {
            return .live
        }
        if ["2", "video", "replay", "recording"].contains(normalized) {
            return .video
        }
        if ["0", "close", "offline", "down", "off", "false", "ended"].contains(normalized) {
            return .close
        }
        return .unknow
    }

    private static func registry() -> PlatformRegistry {
        let manager = LiveParsePlugins.shared
        let root = manager.storage.pluginsRootDirectory
        let bundle = manager.bundle
        while true {
            let key = RegistryKey(
                pluginsRootPath: root.standardizedFileURL.path, bundlePath: bundle.bundlePath,
                revision: LiveParsePluginStorage.currentMutationRevision, playlists: PlaylistInstanceStore.shared.all()
            )
            if let cached = registryCache.withLock({ $0 }), cached.0 == key { return cached.1 }
            let registry = buildRegistry(pluginsRoot: root, bundle: bundle, playlists: key.playlists)
            guard key.playlists == PlaylistInstanceStore.shared.all() else { continue }
            let isCurrent = registryCache.withLock {
                guard key.revision == LiveParsePluginStorage.currentMutationRevision else { return false }
                $0 = (key, registry)
                return true
            }
            if isCurrent { return registry }
        }
    }

    private static func buildRegistry(pluginsRoot: URL, bundle: Bundle, playlists: [PlaylistInstance]) -> PlatformRegistry {
        var candidatesByPluginId: [String: ManifestCandidate] = [:]

        for candidate in cachedBuiltInCandidates(bundle: bundle) {
            mergeCandidate(candidate, into: &candidatesByPluginId)
        }

        for manifestURL in discoverSandboxManifestURLs(pluginsRoot: pluginsRoot) {
            guard let candidate = makeCandidate(from: manifestURL, sourcePriority: 2) else { continue }
            mergeCandidate(candidate, into: &candidatesByPluginId)
        }

        let pluginPlatforms = candidatesByPluginId.values
            .map(\.platform)
            .sorted(by: sortPlatform)
        // 播放列表平台排在插件平台之后，按添加顺序。
        let platforms = pluginPlatforms + playlists.map(\.platform)

        var byPluginId: [String: LiveParseJSPlatform] = [:]
        var byLiveType: [LiveType: LiveParseJSPlatform] = [:]

        for platform in platforms {
            byPluginId[platform.pluginId] = platform
            for liveType in platform.liveTypes where byLiveType[liveType] == nil {
                byLiveType[liveType] = platform
            }
        }

        return PlatformRegistry(platforms: platforms, byLiveType: byLiveType, byPluginId: byPluginId)
    }

    private static func cachedBuiltInCandidates(bundle: Bundle) -> [ManifestCandidate] {
        let path = bundle.bundlePath
        if let cached = builtInCandidates.withLock({ $0[path] }) { return cached }
        let candidates = discoverBuiltInManifestURLs(bundle: bundle).compactMap {
            makeCandidate(from: $0, sourcePriority: 1)
        }
        return builtInCandidates.withLock {
            if let cached = $0[path] { return cached }
            $0[path] = candidates
            return candidates
        }
    }

    private static func makeCandidate(from manifestURL: URL, sourcePriority: Int) -> ManifestCandidate? {
        guard let manifest = try? LiveParsePluginManifest.load(from: manifestURL) else { return nil }
        // `playlist:` 是宿主播放列表平台的保留命名空间，插件不得占用。
        let liveTypes = manifest.liveTypes
            .compactMap { LiveType(rawValue: $0) }
            .filter { !PlaylistPlatformIdentity.isPlaylist($0) }
        guard !manifest.pluginId.isEmpty,
              !PlaylistPlatformIdentity.isPlaylist(manifest.pluginId),
              !liveTypes.isEmpty else { return nil }

        let platform = LiveParseJSPlatform(
            pluginId: manifest.pluginId,
            liveTypes: liveTypes,
            platformName: manifest.displayName,
            platformDescription: manifest.platformDescription,
            shareResolve: manifest.shareResolve,
            nativeStream: manifest.nativeStream,
            hostBehavior: manifest.hostBehavior,
            sessionMigration: manifest.sessionMigration
        )
        return ManifestCandidate(platform: platform, version: manifest.version, sourcePriority: sourcePriority)
    }

    private static func mergeCandidate(_ candidate: ManifestCandidate, into storage: inout [String: ManifestCandidate]) {
        guard let existing = storage[candidate.platform.pluginId] else {
            storage[candidate.platform.pluginId] = candidate
            return
        }

        let versionCompare = semverCompare(candidate.version, existing.version)
        if versionCompare > 0 {
            storage[candidate.platform.pluginId] = candidateWithManifestFallbacks(candidate, fallback: existing)
            return
        }
        if versionCompare < 0 {
            storage[candidate.platform.pluginId] = candidateWithManifestFallbacks(existing, fallback: candidate)
            return
        }

        if candidate.sourcePriority > existing.sourcePriority {
            storage[candidate.platform.pluginId] = candidateWithManifestFallbacks(candidate, fallback: existing)
        } else {
            storage[candidate.platform.pluginId] = candidateWithManifestFallbacks(existing, fallback: candidate)
        }
    }

    private static func candidateWithManifestFallbacks(
        _ primary: ManifestCandidate,
        fallback: ManifestCandidate
    ) -> ManifestCandidate {
        let shareResolve = primary.platform.shareResolve ?? fallback.platform.shareResolve
        let nativeStream = primary.platform.nativeStream ?? fallback.platform.nativeStream
        let hostBehavior = primary.platform.hostBehavior ?? fallback.platform.hostBehavior
        let sessionMigration = primary.platform.sessionMigration ?? fallback.platform.sessionMigration
        guard shareResolve != primary.platform.shareResolve ||
                nativeStream != primary.platform.nativeStream ||
                hostBehavior != primary.platform.hostBehavior ||
                sessionMigration != primary.platform.sessionMigration else {
            return primary
        }

        return ManifestCandidate(
            platform: LiveParseJSPlatform(
                pluginId: primary.platform.pluginId,
                liveTypes: primary.platform.liveTypes,
                platformName: primary.platform.platformName,
                platformDescription: primary.platform.platformDescription,
                shareResolve: shareResolve,
                nativeStream: nativeStream,
                hostBehavior: hostBehavior,
                sessionMigration: sessionMigration
            ),
            version: primary.version,
            sourcePriority: primary.sourcePriority
        )
    }

    private static func discoverSandboxManifestURLs(pluginsRoot: URL) -> [URL] {
        guard FileManager.default.fileExists(atPath: pluginsRoot.path),
              let pluginDirs = try? FileManager.default.contentsOfDirectory(
                at: pluginsRoot,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        var result: [URL] = []
        for pluginDir in pluginDirs where pluginDir.hasDirectoryPath {
            guard let versionDirs = try? FileManager.default.contentsOfDirectory(
                at: pluginDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for versionDir in versionDirs where versionDir.hasDirectoryPath {
                let manifestURL = versionDir.appendingPathComponent("manifest.json", isDirectory: false)
                if FileManager.default.fileExists(atPath: manifestURL.path) {
                    result.append(manifestURL)
                }
            }
        }

        return result
    }

    private static func discoverBuiltInManifestURLs(bundle: Bundle) -> [URL] {
        guard let resourceURL = bundle.resourceURL else {
            return []
        }

        let pluginsRoot = resourceURL.appendingPathComponent("Plugins", isDirectory: true)
        if FileManager.default.fileExists(atPath: pluginsRoot.path) {
            return discoverManifestURLsInFolderMode(pluginsRoot: pluginsRoot)
        }
        return discoverManifestURLsInFlatMode(resourceURL: resourceURL)
    }

    private static func discoverManifestURLsInFolderMode(pluginsRoot: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: pluginsRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [URL] = []
        for case let url as URL in enumerator where url.lastPathComponent == "manifest.json" {
            result.append(url)
        }
        return result
    }

    private static func discoverManifestURLsInFlatMode(resourceURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: resourceURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix("lp_plugin_") && name.hasSuffix("_manifest.json") {
                result.append(url)
            }
        }
        return result
    }

    private static func sortPlatform(lhs: LiveParseJSPlatform, rhs: LiveParseJSPlatform) -> Bool {
        let leftNumber = Int(lhs.liveType.rawValue)
        let rightNumber = Int(rhs.liveType.rawValue)

        switch (leftNumber, rightNumber) {
        case let (l?, r?) where l != r:
            return l < r
        case (nil, nil):
            return lhs.pluginId < rhs.pluginId
        case (nil, _?):
            return false
        case (_?, nil):
            return true
        default:
            return lhs.pluginId < rhs.pluginId
        }
    }

    private static func semverCompare(_ lhs: String, _ rhs: String) -> Int {
        func parts(_ text: String) -> [Int] {
            text.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        }

        let left = parts(lhs)
        let right = parts(rhs)

        for index in 0..<3 where left[index] != right[index] {
            return left[index] < right[index] ? -1 : 1
        }
        return 0
    }
}

private struct PluginLiveStatePayload: Decodable {
    let liveState: String?
    let stateNumber: Int?
    let rawState: String?
    let isLive: Bool?

    private enum CodingKeys: String, CodingKey {
        case liveState
        case state
        case stateNumber
        case rawState
        case status
        case isLive
        case live
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if let value = try? single.decode(String.self) {
                liveState = value
                stateNumber = Int(value)
                rawState = value
                isLive = nil
                return
            }
            if let value = try? single.decode(Int.self) {
                liveState = String(value)
                stateNumber = value
                rawState = String(value)
                isLive = nil
                return
            }
            if let value = try? single.decode(Bool.self) {
                liveState = nil
                stateNumber = nil
                rawState = nil
                isLive = value
                return
            }
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)

        liveState = container.decodeLossyStringIfPresent(forKey: .liveState)

        if let state = try? container.decode(Int.self, forKey: .state) {
            stateNumber = state
        } else if let state = try? container.decode(String.self, forKey: .state), let intValue = Int(state) {
            stateNumber = intValue
        } else {
            stateNumber = container.decodeLossyIntIfPresent(forKey: .stateNumber)
        }

        rawState = container.decodeLossyStringIfPresent(forKey: .status)
            ?? container.decodeLossyStringIfPresent(forKey: .rawState)

        if let live = try? container.decode(Bool.self, forKey: .isLive) {
            isLive = live
        } else if let live = try? container.decode(Bool.self, forKey: .live) {
            isLive = live
        } else if let liveString = container.decodeLossyStringIfPresent(forKey: .live) {
            isLive = ["1", "true", "yes", "live"].contains(liveString.lowercased())
        } else {
            isLive = nil
        }
    }
}
