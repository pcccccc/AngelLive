import Foundation
import os.lock

public enum FavoriteIdentityKey: String, Sendable {
    case roomId
    case userId
}

public enum PlatformHostBehavior {
    public static func favoriteIdentityKey(for liveType: LiveType) -> FavoriteIdentityKey {
        guard let rawValue = behavior(for: liveType)?.favoriteIdentityKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawValue.isEmpty else {
            return .roomId
        }
        switch rawValue {
        case "userid", "user_id":
            return .userId
        case "roomid", "room_id":
            return .roomId
        default:
            return .roomId
        }
    }

    public static func shouldPreserveFavoriteRoomInfoOnRefresh(for liveType: LiveType) -> Bool {
        behavior(for: liveType)?.preserveFavoriteRoomInfoOnRefresh == true
    }

    public static func liveStateOnFavoriteRefreshFailure(for liveType: LiveType) -> LiveState {
        guard let rawValue = behavior(for: liveType)?.liveStateFailureFallback,
              let liveState = LiveState(rawValue: rawValue) else {
            return .unknow
        }
        return liveState
    }

    public static func supportsLiveEndPolling(for liveType: LiveType) -> Bool {
        if let declared = behavior(for: liveType)?.supportsLiveEndPolling {
            return declared
        }
        return PlatformCapability.supports(.liveState, for: liveType)
    }

    public static func declaredOrientation(for liveType: LiveType) -> HostContentOrientation? {
        guard let platform = SandboxPluginCatalog.platform(for: liveType), !platform.isHostProvided else { return nil }
        if let selected = try? LiveParsePlugins.shared.resolveManifest(pluginId: platform.pluginId) {
            return selected.manifest.hostBehavior?.declaredOrientation
        }
        return platform.hostBehavior?.declaredOrientation
    }

    public static func declaredOrientation(for room: LiveModel) -> HostContentOrientation? {
        declaredOrientation(for: room.liveType)
    }

    public static func isPlayableRoom(_ room: LiveModel) -> Bool {
        isPlayableRoom(room, includesOnDemand: true)
    }

    public static func isPlayableRoom(_ room: LiveModel, includesOnDemand: Bool) -> Bool {
        let platform = SandboxPluginCatalog.platform(for: room.liveType)
        let manifest = includesOnDemand && platform?.isHostProvided == false
            ? platform.flatMap { try? LiveParsePlugins.shared.resolveManifest(pluginId: $0.pluginId).manifest }
            : nil
        return isPlayableRoom(room, manifest: manifest, playableLiveStates: platform?.hostBehavior?.playableLiveStates)
    }

    static func isPlayableRoom(_ room: LiveModel, manifest: LiveParsePluginManifest?,
                               playableLiveStates: [String]? = nil) -> Bool {
        if let manifest, declaresOnDemand(manifest) { return true }
        let state = room.liveState ?? LiveState.unknow.rawValue
        guard let playableLiveStates, !playableLiveStates.isEmpty else { return state == LiveState.live.rawValue }
        return playableLiveStates.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == state && !state.isEmpty }
    }

    static func declaresOnDemand(_ manifest: LiveParsePluginManifest) -> Bool {
        presentationKind(for: manifest).isOnDemand
    }

    public static func presentationKind(for manifest: LiveParsePluginManifest) -> PlatformContentPresentationKind {
        presentationKind(for: manifest.hostBehavior)
    }

    public static func presentationKind(for hostBehavior: ManifestHostBehavior?) -> PlatformContentPresentationKind {
        guard let hostBehavior else { return .live }
        if hostBehavior.selectsShortDramaEpisodes {
            return .shortDrama
        }
        if hostBehavior.contentKind == "longVideo",
           hostBehavior.episodeSelection == nil || hostBehavior.episodeSelection == "qualityList" {
            return .longVideo
        }
        if hostBehavior.contentKind == "vod" {
            return .vod
        }
        return .live
    }

    public static func presentationKind(for liveType: LiveType) -> PlatformContentPresentationKind {
        guard !DirectStreamPlatformIdentity.isDirectStream(liveType),
              !PlaylistPlatformIdentity.isPlaylist(liveType) else {
            return .live
        }
        return presentationKind(for: behavior(for: liveType))
    }

    public static func contentCategory(for liveType: LiveType) -> FavoriteContentCategory {
        presentationKind(for: liveType).favoriteCategory
    }

    public static func isOnDemand(_ liveType: LiveType) -> Bool {
        presentationKind(for: liveType).isOnDemand
    }

    /// 仅当 `liveType` 明确属于当前已安装插件或宿主原生来源时返回权威归类；
    /// 未安装/未知来源返回 nil，避免覆盖远端或本地持久化的历史分类。
    public static func installedPluginContentCategory(for liveType: LiveType) -> FavoriteContentCategory? {
        if DirectStreamPlatformIdentity.isDirectStream(liveType)
            || PlaylistPlatformIdentity.isPlaylist(liveType) {
            return .live
        }
        guard let platform = SandboxPluginCatalog.platform(for: liveType), !platform.isHostProvided else {
            return nil
        }
        return presentationKind(for: effectiveBehavior(platform)).favoriteCategory
    }

    /// 两级收藏内容归类：
    /// 1. 若对应插件当前已安装（或为原生直链/播放列表），始终以已选版本 manifest 为权威真相；
    /// 2. 若插件已卸载或新设备尚未安装，回退读取持久化 `room.contentCategory`；
    /// 3. 均不可判定时兜底 `.live`。
    public static func resolvedContentCategory(for room: LiveModel) -> FavoriteContentCategory {
        if let authoritative = installedPluginContentCategory(for: room.liveType) {
            return authoritative
        }
        return room.contentCategory ?? .live
    }

    static func resolvedContentCategory(
        for room: LiveModel,
        installedBehaviorForLiveType: (LiveType) -> ManifestHostBehavior??
    ) -> FavoriteContentCategory {
        if DirectStreamPlatformIdentity.isDirectStream(room.liveType)
            || PlaylistPlatformIdentity.isPlaylist(room.liveType) {
            return .live
        }
        if let installedBehavior = installedBehaviorForLiveType(room.liveType) {
            return presentationKind(for: installedBehavior).favoriteCategory
        }
        return room.contentCategory ?? .live
    }

    public static var hasInstalledShortDramaPlugin: Bool {
        installedOnDemandCapabilities.contains(.shortDrama)
    }

    public static var hasInstalledLongVideoPlugin: Bool {
        installedOnDemandCapabilities.contains(.longVideo)
    }

    public static var hasInstalledOnDemandPlugin: Bool {
        !installedOnDemandCapabilities.isEmpty
    }

    public static var installedOnDemandCapabilities: OnDemandCapabilities {
        installedOnDemandCapabilities(in: SandboxPluginCatalog.installedPluginMap())
    }

    /// 只遍历沙盒安装目录。选中版本未声明 hostBehavior 代表直播，不能沿用其他版本的声明。
    static func installedOnDemandCapabilities(
        in plugins: [String: SandboxPluginMetadata],
        selectedKind: (String) -> PlatformContentPresentationKind? = { id in
            guard let selected = try? LiveParsePlugins.shared.resolveManifest(pluginId: id) else { return nil }
            return presentationKind(for: selected.manifest)
        }
    ) -> OnDemandCapabilities {
        var result: OnDemandCapabilities = []
        for metadata in plugins.values {
            let types = metadata.liveTypes.isEmpty ? [metadata.pluginId] : metadata.liveTypes
            guard types.contains(where: { raw in
                guard let type = LiveType(rawValue: raw) else { return false }
                return !DirectStreamPlatformIdentity.isDirectStream(type) && !PlaylistPlatformIdentity.isPlaylist(type)
            }) else { continue }
            let kind = selectedKind(metadata.pluginId) ?? presentationKind(for: metadata.hostBehavior)
            result.formUnion(OnDemandCapabilities(kind.favoriteCategory))
            if result == [.shortDrama, .longVideo] { break }
        }
        return result
    }

    public static func externalRoomURL(for liveType: LiveType, roomId: String, userId: String) -> URL? {
        externalRoomURL(template: behavior(for: liveType)?.externalRoomURLTemplate, roomId: roomId, userId: userId)
    }

    static func externalRoomURL(template: String?, roomId: String, userId: String) -> URL? {
        let roomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        let userId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let template = template?.trimmingCharacters(in: .whitespacesAndNewlines), !template.isEmpty else {
            return validatedOriginalURL(roomId)
        }

        guard !template.contains("{roomId}") || !roomId.isEmpty,
              !template.contains("{userId}") || !userId.isEmpty else { return nil }
        let link = template
            .replacingOccurrences(of: "{roomId}", with: roomId)
            .replacingOccurrences(of: "{userId}", with: userId)
        guard !link.contains("{"), !link.contains("}") else { return nil }
        return validatedOriginalURL(link)
    }

    static func validatedOriginalURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    private enum OriginalRoomLink {
        case direct(URL)
        case directStream
        case playlist(UUID)
        case roomDetail
    }

    /// 菜单只判断可用路径。频道查询和详情补全留到用户选择后执行。
    private static func originalRoomLink(for room: LiveModel) -> OriginalRoomLink? {
        guard room.liveType != .placeholder else { return nil }
        let roomId = room.roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        if DirectStreamPlatformIdentity.isDirectStream(room.liveType) {
            return roomId.isEmpty ? nil : .directStream
        }
        if let id = PlaylistPlatformIdentity.instanceID(from: room.liveType.rawValue) {
            guard !roomId.isEmpty, PlaylistInstanceStore.shared.instance(id: id) != nil else { return nil }
            return .playlist(id)
        }
        let template = behavior(for: room.liveType)?.externalRoomURLTemplate
        if let url = externalRoomURL(template: template, roomId: roomId, userId: room.userId) {
            return .direct(url)
        }
        guard template?.contains("{userId}") == true,
              room.userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !roomId.isEmpty, PlatformCapability.supports(.roomDetail, for: room.liveType) else { return nil }
        return .roomDetail
    }

    public static func canResolveOriginalRoomURL(for room: LiveModel) -> Bool {
        originalRoomLink(for: room) != nil
    }

    public static func resolveOriginalRoomURL(for room: LiveModel) async -> URL? {
        await resolveOriginalRoomURL(for: room, directStreams: .shared)
    }

    static func resolveOriginalRoomURL(for room: LiveModel, directStreams: DirectStreamPlatformService) async -> URL? {
        switch originalRoomLink(for: room) {
        case .direct(let url):
            return url
        case .directStream:
            return await directStreams.originalStreamURL(roomId: room.roomId)
        case .playlist(let id):
            return await PlaylistPlatformService.shared.originalStreamURL(instanceID: id, roomId: room.roomId)
        case .roomDetail:
            guard let detail = try? await ApiManager.fetchLastestLiveInfo(liveModel: room) else { return nil }
            let roomId = detail.roomId.trimmingCharacters(in: .whitespacesAndNewlines)
            return externalRoomURL(for: room.liveType, roomId: roomId.isEmpty ? room.roomId : roomId, userId: detail.userId)
        case nil:
            return nil
        }
    }

    public static func themeColorHex(for liveType: LiveType) -> String? {
        let normalized = behavior(for: liveType)?.themeColor?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized?.isEmpty == false ? normalized : nil
    }

    public static func imageLoadingPolicy(for liveType: LiveType) -> ResolvedPluginImageLoadingPolicy? {
        guard let platform = SandboxPluginCatalog.platform(for: liveType), !platform.isHostProvided else {
            return nil
        }
        return imageLoadingPolicy(
            forPluginId: platform.pluginId,
            manager: LiveParsePlugins.shared,
            fallbackBehavior: platform.hostBehavior
        )
    }

    public static func imageLoadingPolicy(forPluginId pluginId: String) -> ResolvedPluginImageLoadingPolicy? {
        let trimmed = pluginId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return imageLoadingPolicy(forPluginId: trimmed, manager: LiveParsePlugins.shared, fallbackBehavior: nil)
    }

    public static func imageLoadingRule(for liveType: LiveType, url: URL) -> ResolvedPluginImageLoadingRule? {
        imageLoadingPolicy(for: liveType)?.matchingRule(for: url)
    }

    public static func imageLoadingRule(forPluginId pluginId: String, url: URL) -> ResolvedPluginImageLoadingRule? {
        imageLoadingPolicy(forPluginId: pluginId)?.matchingRule(for: url)
    }

    private struct ImagePolicyCacheKey: Hashable {
        let pluginId: String
        let manifestURL: URL?
        let storageMutationRevision: UInt64
        let declaration: ManifestImageLoading
    }

    private static let compiledImagePolicyCache = OSAllocatedUnfairLock(
        initialState: [ImagePolicyCacheKey: ResolvedPluginImageLoadingPolicy?]()
    )

    static func imageLoadingPolicy(
        forPluginId pluginId: String,
        manager: LiveParsePluginManager,
        fallbackBehavior: ManifestHostBehavior? = nil
    ) -> ResolvedPluginImageLoadingPolicy? {
        let storageRevision = LiveParsePluginStorage.currentMutationRevision
        let resolved = try? manager.resolveManifest(pluginId: pluginId)
        guard let declaration = resolved?.manifest.hostBehavior?.imageLoading ?? fallbackBehavior?.imageLoading else {
            return nil
        }
        let cacheKey = ImagePolicyCacheKey(
            pluginId: pluginId,
            manifestURL: resolved?.manifestURL,
            storageMutationRevision: storageRevision,
            declaration: declaration
        )
        if let cached = compiledImagePolicyCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        let compiled = PluginImageDataTransformer.compile(declaration)
        compiledImagePolicyCache.withLock { cache in
            if cache.count >= 64 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[cacheKey] = compiled
        }
        return compiled
    }

    private static func effectiveBehavior(_ platform: LiveParseJSPlatform) -> ManifestHostBehavior? {
        guard let selected = try? LiveParsePlugins.shared.resolveManifest(pluginId: platform.pluginId) else {
            return platform.hostBehavior
        }
        return selected.manifest.hostBehavior
    }

    private static func behavior(for liveType: LiveType) -> ManifestHostBehavior? {
        guard let platform = SandboxPluginCatalog.platform(for: liveType), !platform.isHostProvided else { return nil }
        return effectiveBehavior(platform)
    }
}
