import Foundation

/// 单个点播/短剧收藏条目的本地续播进度摘要（零网络查询）。
public struct OnDemandFavoriteProgressSummary: Equatable, Sendable {
    public let position: Double
    public let duration: Double
    public let fractionWatched: Double?
    public let isCompleted: Bool
    public let episodeNumber: Int?
    public let episodeTitle: String?
    public let workKind: VodWorkKind?
    public let lastWatchedAt: Date?
    public let displayText: String

    public init(
        position: Double,
        duration: Double,
        fractionWatched: Double?,
        isCompleted: Bool,
        episodeNumber: Int? = nil,
        episodeTitle: String? = nil,
        workKind: VodWorkKind? = nil,
        lastWatchedAt: Date? = nil,
        displayText: String
    ) {
        self.position = position
        self.duration = duration
        self.fractionWatched = fractionWatched
        self.isCompleted = isCompleted
        self.episodeNumber = episodeNumber
        self.episodeTitle = episodeTitle
        self.workKind = workKind
        self.lastWatchedAt = lastWatchedAt
        self.displayText = displayText
    }
}

/// 桥接 `VodProgressStore` 与 `ShortDramaProgressStore` 的本地续播进度查询助手。
///
/// 全程仅访问本地存储与内存快照，不触发任何网络请求。
@MainActor
public struct OnDemandProgressLookup {
    private let vodStore: VodProgressStore
    private let shortDramaStore: ShortDramaProgressStore
    private let pluginIDResolver: @MainActor (LiveType) -> String?
    private let categoryResolver: @MainActor (LiveModel) -> FavoriteContentCategory

    public static let shared = OnDemandProgressLookup()

    /// 换集、暂停和退出播放时刷新仍在屏幕上的海报。周期采样和定时写盘不触发列表重排。
    public var presentationRevision: UInt {
        vodStore.explicitFlushRevision &+ shortDramaStore.explicitFlushRevision
    }

    public init(
        vodStore: VodProgressStore = .shared,
        shortDramaStore: ShortDramaProgressStore = .shared,
        pluginIDResolver: (@MainActor (LiveType) -> String?)? = nil,
        categoryResolver: (@MainActor (LiveModel) -> FavoriteContentCategory)? = nil
    ) {
        self.vodStore = vodStore
        self.shortDramaStore = shortDramaStore
        self.pluginIDResolver = pluginIDResolver ?? Self.defaultPluginID(for:)
        self.categoryResolver = categoryResolver ?? { PlatformHostBehavior.resolvedContentCategory(for: $0) }
    }

    /// 异步加载并构建一组收藏条目的续播进度映射（键为 `room.id`）。
    /// 对未缓存的作品会通过 store 的磁盘 actor 异步读取，避免阻塞主线程。
    public func lookup(for rooms: [LiveModel]) async -> [String: OnDemandFavoriteProgressSummary] {
        var result: [String: OnDemandFavoriteProgressSummary] = [:]
        result.reserveCapacity(rooms.count)

        for room in rooms {
            guard !Task.isCancelled else { break }
            if let summary = await summaryAsync(for: room) {
                result[room.id] = summary
            }
        }
        return result
    }

    /// 仅基于当前已加载的历史/缓存快照同步查询续播进度，不发起磁盘全量扫描。
    public func cachedLookup(for rooms: [LiveModel]) -> [String: OnDemandFavoriteProgressSummary] {
        var result: [String: OnDemandFavoriteProgressSummary] = [:]
        result.reserveCapacity(rooms.count)

        let vodByKey = Dictionary(
            vodStore.historyEntries.map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let dramaByKey = Dictionary(
            shortDramaStore.historyEntries.map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let dramaByRoomAndType = Dictionary(
            shortDramaStore.historyEntries.compactMap { entry -> (String, ShortDramaHistoryEntry)? in
                guard let liveType = entry.room?.liveType else { return nil }
                return ("\(liveType.rawValue)-\(entry.key.roomID)", entry)
            },
            uniquingKeysWith: { first, _ in first }
        )

        for room in rooms {
            let category = categoryResolver(room)
            guard category.isOnDemand else { continue }
            let pluginID = resolvedPluginID(for: room)
            switch category {
            case .longVideo:
                if let pluginID,
                   let entry = vodByKey[VodProgressKey(pluginID: pluginID, workID: room.roomId)] {
                    result[room.id] = Self.makeSummary(from: entry)
                }
            case .shortDrama:
                if let pluginID,
                   let entry = dramaByKey[ShortDramaProgressKey(pluginID: pluginID, roomID: room.roomId)] {
                    result[room.id] = Self.makeSummary(from: entry)
                } else if let entry = dramaByRoomAndType[room.id] {
                    result[room.id] = Self.makeSummary(from: entry)
                }
            case .live:
                continue
            }
        }

        return result
    }

    public func summaryAsync(for room: LiveModel) async -> OnDemandFavoriteProgressSummary? {
        let category = categoryResolver(room)
        guard category.isOnDemand else { return nil }
        guard let pluginID = resolvedPluginID(for: room) else { return nil }

        switch category {
        case .longVideo:
            let key = VodProgressKey(pluginID: pluginID, workID: room.roomId)
            guard let snapshot = try? await vodStore.loadAsync(for: key) else { return nil }
            return Self.makeSummary(from: snapshot)

        case .shortDrama:
            let key = ShortDramaProgressKey(pluginID: pluginID, roomID: room.roomId)
            guard let snapshot = try? await shortDramaStore.loadAsync(for: key) else { return nil }
            return Self.makeSummary(from: snapshot)

        case .live:
            return nil
        }
    }

    // MARK: - Snapshot & Entry Conversion

    static func makeSummary(from snapshot: VodProgressSnapshot) -> OnDemandFavoriteProgressSummary? {
        guard let episodeID = snapshot.lastEpisodeID,
              let progress = snapshot.episodes[episodeID] else {
            return nil
        }
        let metadata = snapshot.historyMetadata
        let sameEpisode = metadata?.episodeID == episodeID
        let episodeNumber = sameEpisode ? metadata?.episodeNumber : nil
        let episodeTitle = sameEpisode ? metadata?.episodeTitle : nil
        let lastWatchedAt = [metadata?.lastWatchedAt, progress.updatedAt].compactMap { $0 }.max()
        return makeSummary(
            position: progress.position,
            duration: progress.duration,
            isCompleted: progress.completed,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle,
            workKind: metadata?.kind,
            lastWatchedAt: lastWatchedAt
        )
    }

    static func makeSummary(from entry: VodHistoryEntry) -> OnDemandFavoriteProgressSummary {
        makeSummary(
            position: entry.position,
            duration: entry.duration,
            isCompleted: entry.completed,
            episodeNumber: entry.episodeNumber,
            episodeTitle: entry.episodeTitle,
            workKind: entry.metadata.kind,
            lastWatchedAt: entry.updatedAt
        )
    }

    static func makeSummary(from snapshot: ShortDramaProgressSnapshot) -> OnDemandFavoriteProgressSummary? {
        guard let episodeID = snapshot.lastEpisodeID,
              let progress = snapshot.episodes[episodeID] else {
            return nil
        }
        let metadata = snapshot.historyMetadata
        let sameEpisode = metadata?.episodeID == episodeID
        let episodeNumber = (sameEpisode ? metadata?.episodeNumber : nil)
            ?? parseShortDramaEpisodeNumber(episodeID: episodeID, key: snapshot.key)
        let episodeTitle = sameEpisode ? metadata?.episodeTitle : nil
        let lastWatchedAt = [metadata?.lastWatchedAt, progress.updatedAt].compactMap { $0 }.max()
        return makeSummary(
            position: progress.position,
            duration: progress.duration,
            isCompleted: progress.completed,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle,
            workKind: .series,
            lastWatchedAt: lastWatchedAt
        )
    }

    static func makeSummary(from entry: ShortDramaHistoryEntry) -> OnDemandFavoriteProgressSummary {
        makeSummary(
            position: entry.position,
            duration: entry.duration,
            isCompleted: entry.completed,
            episodeNumber: entry.episodeNumber,
            episodeTitle: entry.episodeTitle,
            workKind: .series,
            lastWatchedAt: entry.updatedAt
        )
    }

    static func makeSummary(
        position: Double,
        duration: Double,
        isCompleted: Bool,
        episodeNumber: Int?,
        episodeTitle: String?,
        workKind: VodWorkKind?,
        lastWatchedAt: Date?
    ) -> OnDemandFavoriteProgressSummary {
        let safePosition = position.isFinite ? max(0, position) : 0
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        let fraction: Double?
        if isCompleted {
            fraction = 1.0
        } else if safeDuration > 0, safePosition > 0 {
            fraction = min(max(safePosition / safeDuration, 0), 1)
        } else {
            fraction = nil
        }

        let displayText = formatDisplayText(
            position: safePosition,
            isCompleted: isCompleted,
            episodeNumber: episodeNumber,
            episodeTitle: episodeTitle,
            workKind: workKind
        )

        return OnDemandFavoriteProgressSummary(
            position: safePosition,
            duration: safeDuration,
            fractionWatched: fraction,
            isCompleted: isCompleted,
            episodeNumber: episodeNumber,
            episodeTitle: normalizedText(episodeTitle),
            workKind: workKind,
            lastWatchedAt: lastWatchedAt,
            displayText: displayText
        )
    }

    static func formatDisplayText(
        position: Double,
        isCompleted: Bool,
        episodeNumber: Int?,
        episodeTitle: String?,
        workKind: VodWorkKind?
    ) -> String {
        if workKind == .movie {
            if isCompleted { return "已看完" }
            if position > 0 { return "已看到 \(formatPlaybackTime(position))" }
            return "继续观看"
        }

        let episodeLabel: String? = episodeNumber.flatMap { $0 > 0 ? "第 \($0) 集" : nil }
            ?? normalizedText(episodeTitle)

        if isCompleted {
            if let episodeLabel {
                return "\(episodeLabel) · 已看完"
            }
            return "已看完"
        }

        if position > 0 {
            let time = formatPlaybackTime(position)
            if let episodeLabel {
                return "看到\(episodeLabel) · \(time)"
            }
            return "已看到 \(time)"
        }

        if let episodeLabel {
            return "看到\(episodeLabel)"
        }
        return "继续观看"
    }

    public static func formatPlaybackTime(_ seconds: Double) -> String {
        let totalSeconds = seconds.isFinite ? max(0, Int(floor(seconds))) : 0
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let remainingSeconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%02d:%02d", minutes, remainingSeconds)
    }

    private func resolvedPluginID(for room: LiveModel) -> String? {
        if let resolved = pluginIDResolver(room.liveType)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !resolved.isEmpty {
            return resolved
        }
        let fallback = room.liveType.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? nil : fallback
    }

    private static func defaultPluginID(for liveType: LiveType) -> String? {
        SandboxPluginCatalog.platform(for: liveType)?.pluginId
            ?? LiveParseJSPlatformManager.platform(for: liveType)?.pluginId
    }

    private static func parseShortDramaEpisodeNumber(episodeID: String, key: ShortDramaProgressKey) -> Int? {
        let prefix = "\(key.pluginID.utf8.count):\(key.pluginID)\(key.roomID.utf8.count):\(key.roomID)"
        guard episodeID.hasPrefix(prefix) else { return nil }
        let suffix = episodeID.dropFirst(prefix.count)
        guard let number = Int(suffix), number > 0 else { return nil }
        return number
    }

    private static func normalizedText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
