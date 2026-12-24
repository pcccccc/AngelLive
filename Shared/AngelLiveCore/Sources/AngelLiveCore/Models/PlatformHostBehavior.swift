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
        manifest.hostBehavior?.selectsShortDramaEpisodes == true
            || VodPluginPolicy.isLongVideoSupported(manifest) || VodPluginPolicy.declaresVodContent(manifest)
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

    private static func behavior(for liveType: LiveType) -> ManifestHostBehavior? {
        guard let platform = SandboxPluginCatalog.platform(for: liveType), !platform.isHostProvided else { return nil }
        let selected = try? LiveParsePlugins.shared.resolveManifest(pluginId: platform.pluginId)
        return selected?.manifest.hostBehavior ?? platform.hostBehavior
    }
}
