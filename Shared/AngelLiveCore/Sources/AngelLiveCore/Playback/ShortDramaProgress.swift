import CryptoKit
import Foundation
import Observation

public struct ShortDramaProgressKey: Codable, Hashable, Sendable {
    public let pluginID: String
    public let roomID: String

    public init(pluginID: String, roomID: String) {
        self.pluginID = pluginID
        self.roomID = roomID
    }

    var isValid: Bool {
        !pluginID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !roomID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var filename: String {
        let identity = "\(pluginID.utf8.count):\(pluginID)\(roomID.utf8.count):\(roomID)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

public struct ShortDramaEpisodeProgress: Codable, Equatable, Sendable {
    public let position: Double
    public let duration: Double
    public let completed: Bool
    public let updatedAt: Date

    public init(position: Double, duration: Double, completed: Bool, updatedAt: Date) {
        self.position = position
        self.duration = duration
        self.completed = completed
        self.updatedAt = updatedAt
    }

    var isValid: Bool {
        position.isFinite && position >= 0 && duration.isFinite && duration > 0
            && position <= duration && updatedAt.timeIntervalSinceReferenceDate.isFinite
    }
}

public struct ShortDramaProgressSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let key: ShortDramaProgressKey
    public fileprivate(set) var lastEpisodeID: String?
    public fileprivate(set) var episodes: [String: ShortDramaEpisodeProgress]
    public fileprivate(set) var historyMetadata: ShortDramaHistoryMetadata?
    public fileprivate(set) var historyHidden: Bool?

    public init(key: ShortDramaProgressKey) {
        version = 1
        self.key = key
        lastEpisodeID = nil
        episodes = [:]
    }

    var isValid: Bool {
        version == 1 && key.isValid && episodes.allSatisfy { !$0.key.isEmpty && $0.value.isValid }
            && (lastEpisodeID.map { episodes[$0] != nil } ?? true)
            && (historyMetadata?.isValid ?? true)
    }
}

/// Classification for one history refresh. Callers replace it after catalog changes;
/// it holds no runtime or process-wide cache, so a fresh snapshot observes pin/reload changes.
public struct ShortDramaHistoryClassification: Sendable {
    fileprivate struct RoomIdentity: Hashable, Sendable {
        let liveType: LiveType
        let roomID: String

        init(_ room: LiveModel) {
            liveType = room.liveType
            roomID = room.roomId
        }

        init(liveType: LiveType, roomID: String) {
            self.liveType = liveType
            self.roomID = roomID
        }
    }

    fileprivate let pluginIDs: [RoomIdentity: String]
    fileprivate var installedCategories: [LiveType: FavoriteContentCategory] = [:]

    static func make(
        for rooms: [LiveModel],
        platforms: () -> [LiveType: LiveParseJSPlatform],
        installedPluginIDs: () -> Set<String>,
        resolveManifest: (String) throws -> LiveParsePluginManifest
    ) -> Self {
        guard !rooms.isEmpty else { return Self(pluginIDs: [:]) }
        let platformMap = platforms()
        let installed = installedPluginIDs()
        var kinds: [String: PlatformContentPresentationKind] = [:]
        var unresolved = Set<String>()
        var installedCategories: [LiveType: FavoriteContentCategory] = [:]
        var pluginIDs: [RoomIdentity: String] = [:]
        for room in rooms {
            guard let platform = platformMap[room.liveType], installed.contains(platform.pluginId) else { continue }
            let kind: PlatformContentPresentationKind
            if let cached = kinds[platform.pluginId] {
                kind = cached
            } else {
                guard !unresolved.contains(platform.pluginId) else { continue }
                guard let manifest = try? resolveManifest(platform.pluginId) else {
                    unresolved.insert(platform.pluginId)
                    continue
                }
                kind = PlatformHostBehavior.presentationKind(for: manifest)
                kinds[platform.pluginId] = kind
            }
            installedCategories[room.liveType] = kind.favoriteCategory
            if kind == .shortDrama { pluginIDs[RoomIdentity(room)] = platform.pluginId }
        }
        return Self(pluginIDs: pluginIDs, installedCategories: installedCategories)
    }
}

extension ShortDramaProgressKey: PlaybackProgressKey {}

extension ShortDramaProgressSnapshot: PlaybackProgressRecord {
    static var invalidSnapshot: any Error { ShortDramaProgressStore.StorageError.invalidSnapshot }
    var lastEpisodeCompleted: Bool { lastEpisodeID.flatMap { episodes[$0]?.completed } ?? false }
    var historyRow: ShortDramaHistoryEntry? {
        guard historyHidden != true, !episodes.isEmpty || historyMetadata != nil else { return nil }
        return ShortDramaHistoryEntry(snapshot: self)
    }

    mutating func setHistoryHidden(_ hidden: Bool?) { historyHidden = hidden }

    static func precedes(_ lhs: ShortDramaHistoryEntry, _ rhs: ShortDramaHistoryEntry) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.key.pluginID != rhs.key.pluginID { return lhs.key.pluginID < rhs.key.pluginID }
        return lhs.key.roomID < rhs.key.roomID
    }
}

/// One small atomic file per drama. Playback URLs and credentials never enter the snapshot.
@MainActor
@Observable
public final class ShortDramaProgressStore {
    public static let shared: ShortDramaProgressStore = {
        #if DEBUG
        if let root = UITestLaunchConfiguration.process?.directory {
            return ShortDramaProgressStore(directory: root.appendingPathComponent("ShortDramaProgress", isDirectory: true),
                                           write: { try $0.write(to: $1, options: .atomic) })
        }
        #endif
        return ShortDramaProgressStore()
    }()
    public enum StorageError: Error { case invalidSnapshot }
    public var historyEntries: [ShortDramaHistoryEntry] { storage.historyEntries }
    public var historyRevision: UInt { storage.historyRevision }
    private(set) var explicitFlushRevision: UInt = 0
    /// The snapshot used by the most recently completed history refresh.
    public private(set) var latestHistoryClassification = ShortDramaHistoryClassification(pluginIDs: [:])
    public var historyWarning: String? {
        storage.historyReadFailed || !storage.writeFailures.isEmpty ? "部分短剧历史暂时无法读取或保存" : nil
    }

    private let storage: PlaybackProgressStorage<ShortDramaProgressSnapshot>
    private let resolveHistoryPlugin: ((LiveModel) -> String?)?
    @ObservationIgnored private var historyLoadGeneration: UInt = 0

    public init(directory: URL? = nil) {
        #if os(tvOS)
        // Like the existing local favorites store, this is best-effort on tvOS and may be purged.
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        storage = .init(directory: directory ?? base.appendingPathComponent("ShortDramaProgress", isDirectory: true))
        resolveHistoryPlugin = nil
    }

    init(directory: URL, write: @escaping (Data, URL) throws -> Void,
         resolveHistoryPlugin: ((LiveModel) -> String?)? = nil) {
        storage = .init(directory: directory, write: write)
        self.resolveHistoryPlugin = resolveHistoryPlugin
    }

    public func load(for key: ShortDramaProgressKey) throws -> ShortDramaProgressSnapshot {
        try storage.load(key)
    }

    public func loadAsync(for key: ShortDramaProgressKey) async throws -> ShortDramaProgressSnapshot {
        try await storage.loadAsync(key)
    }

    public func updateEpisode(
        _ progress: ShortDramaEpisodeProgress, episodeID: String, for key: ShortDramaProgressKey,
        historyMetadata: ShortDramaHistoryMetadata? = nil
    ) throws {
        guard progress.isValid, !episodeID.isEmpty, historyMetadata?.isValid ?? true else {
            throw StorageError.invalidSnapshot
        }
        try storage.update(key) { snapshot in
            snapshot.episodes[episodeID] = progress
            snapshot.lastEpisodeID = episodeID
            if let historyMetadata { snapshot.historyMetadata = historyMetadata }
        }
    }

    /// For synchronous host callbacks. Observe historyEntries or await loadHistoryAsync for completion.
    public func loadHistory(
        legacyRooms: [LiveModel] = [],
        classification: ShortDramaHistoryClassification? = nil
    ) {
        // Reserve the generation before scheduling. A later awaited load may
        // already be running by the time the synchronous caller's task starts.
        historyLoadGeneration &+= 1
        let generation = historyLoadGeneration
        if resolveHistoryPlugin != nil {
            storage.loadInjectedHistory()
            let resolved = classification ?? historyClassification(for: legacyRooms)
            guard generation == historyLoadGeneration else { return }
            migrateLegacyHistory(legacyRooms, classification: resolved)
            if generation == historyLoadGeneration { latestHistoryClassification = resolved }
            return
        }
        Task { await refreshHistory(legacyRooms, classification: classification, generation: generation) }
    }

    public func loadHistoryAsync(
        legacyRooms: [LiveModel] = [],
        classification: ShortDramaHistoryClassification? = nil
    ) async {
        guard !Task.isCancelled else { return }
        historyLoadGeneration &+= 1
        await refreshHistory(legacyRooms, classification: classification, generation: historyLoadGeneration)
    }

    private func refreshHistory(
        _ legacyRooms: [LiveModel], classification: ShortDramaHistoryClassification?, generation: UInt
    ) async {
        guard generation == historyLoadGeneration else { return }
        await storage.loadHistory()
        guard !Task.isCancelled, generation == historyLoadGeneration else { return }
        let resolved: ShortDramaHistoryClassification
        if let classification { resolved = classification }
        else { resolved = await historyClassificationAsync(for: legacyRooms) }
        guard !Task.isCancelled, generation == historyLoadGeneration else { return }
        if !legacyRooms.isEmpty {
            migrateLegacyHistory(legacyRooms, classification: resolved)
            // historyWarning reports write failures. A failed metadata write
            // doesn't invalidate the classification of the current catalog.
            try? await storage.flushPendingWrites()
            guard !Task.isCancelled, generation == historyLoadGeneration else { return }
        }
        latestHistoryClassification = resolved
    }

    public func historyClassificationAsync(for rooms: [LiveModel]) async -> ShortDramaHistoryClassification {
        guard !rooms.isEmpty else { return .init(pluginIDs: [:]) }
        if resolveHistoryPlugin != nil { return historyClassification(for: rooms) }
        return await Self.classifyAsync(rooms)
    }

    @concurrent
    private static func classifyAsync(_ rooms: [LiveModel]) async -> ShortDramaHistoryClassification {
        classify(rooms)
    }

    /// Classification includes hidden records, so removing a drama cannot move it into live history.
    public func isShortDramaHistory(_ room: LiveModel) -> Bool {
        isShortDramaHistory(room, classification: historyClassification(for: [room]))
    }

    public func isShortDramaHistory(_ room: LiveModel, classification: ShortDramaHistoryClassification) -> Bool {
        if classification.pluginIDs[.init(room)] != nil { return true }
        return storage.records.contains {
            $0.key.roomID == room.roomId
                && $0.historyMetadata?.recordedLiveType == room.liveType
        }
    }

    public func historyClassification(for rooms: [LiveModel]) -> ShortDramaHistoryClassification {
        if let resolveHistoryPlugin {
            var pluginIDs: [ShortDramaHistoryClassification.RoomIdentity: String] = [:]
            for room in rooms {
                if let pluginID = resolveHistoryPlugin(room) { pluginIDs[.init(room)] = pluginID }
            }
            return ShortDramaHistoryClassification(pluginIDs: pluginIDs)
        }
        return Self.classify(rooms)
    }

    private nonisolated static func classify(_ rooms: [LiveModel]) -> ShortDramaHistoryClassification {
        .make(
            for: rooms,
            platforms: LiveParseJSPlatformManager.platformSnapshot,
            installedPluginIDs: { Set(SandboxPluginCatalog.installedPluginMap().keys) },
            resolveManifest: { try LiveParsePlugins.shared.resolveManifest(pluginId: $0).manifest }
        )
    }

    public func liveHistory(from rooms: [LiveModel], classification: ShortDramaHistoryClassification) -> [LiveModel] {
        let recordedRooms = Set(storage.records.compactMap { entry -> ShortDramaHistoryClassification.RoomIdentity? in
            guard let liveType = entry.historyMetadata?.recordedLiveType else { return nil }
            return .init(liveType: liveType, roomID: entry.key.roomID)
        })
        return rooms.filter {
            let identity = ShortDramaHistoryClassification.RoomIdentity($0)
            let category = classification.installedCategories[$0.liveType] ?? $0.contentCategory
            return classification.pluginIDs[identity] == nil && !recordedRooms.contains(identity)
                && category?.isOnDemand != true
        }
    }

    public func removeHistory(for key: ShortDramaProgressKey) throws {
        _ = try load(for: key)
        try storage.hide([key])
    }

    public func clearHistory() throws {
        try storage.clearHistory()
    }

    /// Ordinary samples must never undo a history removal.
    func recordPlaybackStarted(metadata: ShortDramaHistoryMetadata, for key: ShortDramaProgressKey,
                               episode: (id: String, sample: ShortDramaEpisodeProgress)? = nil) throws {
        guard metadata.isValid else { throw StorageError.invalidSnapshot }
        if let episode, episode.id.isEmpty || !episode.sample.isValid { throw StorageError.invalidSnapshot }
        try storage.update(key, playbackStarted: true) {
            if let episode {
                $0.episodes[episode.id] = episode.sample
                $0.lastEpisodeID = episode.id
            }
            $0.historyMetadata = metadata
            $0.historyHidden = false
        }
        try flush(for: key)
    }

    private func migrateLegacyHistory(_ rooms: [LiveModel], classification: ShortDramaHistoryClassification) {
        var records: [ShortDramaProgressKey: ShortDramaProgressSnapshot] = [:]
        var failures = Set<ShortDramaProgressKey>()
        for room in rooms {
            guard let pluginID = classification.pluginIDs[.init(room)] else { continue }
            let key = ShortDramaProgressKey(pluginID: pluginID, roomID: room.roomId)
            guard records[key] == nil, var record = storage.cached(key),
                  let updatedAt = record.episodes.values.lazy.map(\.updatedAt).max() else { continue }
            if record.historyMetadata == nil {
                record.historyMetadata = ShortDramaHistoryMetadata(room: room, lastWatchedAt: updatedAt)
            } else {
                if failedToSave(key) { failures.insert(key) }
                continue
            }
            records[key] = record
        }
        do { try storage.migrate(records, retrying: failures) }
        catch { return } // The injected writer also records the failure in historyWarning.
    }

    public func flush(for key: ShortDramaProgressKey) throws {
        try storage.flush(key, now: .now)
        explicitFlushRevision &+= 1
    }

    public func flushIfNeeded(for key: ShortDramaProgressKey, now: Date = .now) throws {
        try storage.flush(key, now: now, periodic: true)
    }

    public func flushPendingWrites() async throws {
        try await storage.flushPendingWrites()
    }

    func failedToSave(_ key: ShortDramaProgressKey) -> Bool { storage.writeFailures[key] != nil }

    /// Test setup seam only. Production hosts submit one accepted episode event at a time.
    func save(_ snapshot: ShortDramaProgressSnapshot) throws {
        guard snapshot.isValid else { throw StorageError.invalidSnapshot }
        try storage.update(snapshot.key) { $0 = snapshot }
        try flush(for: snapshot.key)
    }
}

/// Validates samples against the active player and keeps EOF sticky until an explicit seek/replay.
public struct ShortDramaProgressSession: Sendable {
    public private(set) var snapshot: ShortDramaProgressSnapshot
    private var playbackID: UUID?
    private var episodeID: String?
    private var acceptsSamples = false
    private var lastPosition: Double?

    var activeEpisodeID: String? { episodeID }

    public init(snapshot: ShortDramaProgressSnapshot) {
        self.snapshot = snapshot
    }

    public func preferredEpisode(in episodes: [ShortDramaEpisode]) -> ShortDramaEpisode? {
        if let saved = episodes.first(where: { $0.id == snapshot.lastEpisodeID }),
           ShortDramaCompletionPolicy.firstPlayableEpisode(in: [saved]) != nil {
            return saved
        }
        return ShortDramaCompletionPolicy.firstPlayableEpisode(in: episodes)
    }

    public mutating func start(playbackID: UUID, episodeID: String) -> Double? {
        self.playbackID = playbackID
        self.episodeID = episodeID
        acceptsSamples = false
        lastPosition = nil
        guard let progress = snapshot.episodes[episodeID], !progress.completed, progress.position > 0 else {
            return nil
        }
        return progress.position
    }

    /// Readiness is accepted once per UUID and only with a usable media duration.
    /// A replay clears an old completion here, never again on later ready/buffer callbacks.
    @discardableResult
    public mutating func ready(playbackID: UUID, duration: Double, updatedAt: Date = .now) -> Bool {
        guard self.playbackID == playbackID, !acceptsSamples, let episodeID,
              duration.isFinite, duration > 0, updatedAt.timeIntervalSinceReferenceDate.isFinite else { return false }
        acceptsSamples = true
        if snapshot.episodes[episodeID]?.completed == true {
            _ = update(episodeID: episodeID, position: 0, duration: duration,
                       completed: false, updatedAt: updatedAt)
        }
        return true
    }

    public mutating func invalidate() {
        playbackID = nil
        episodeID = nil
        acceptsSamples = false
        lastPosition = nil
    }

    @discardableResult
    public mutating func record(
        playbackID: UUID, position: Double, duration: Double, updatedAt: Date = .now
    ) -> Bool {
        guard acceptsSamples, self.playbackID == playbackID, let episodeID,
              position.isFinite, position >= 0, duration.isFinite, duration > 0 else { return false }
        // Periodic samples after EOF must not undo the recorded completion.
        let completed = snapshot.episodes[episodeID]?.completed == true
        let target = completed ? duration : min(position, duration)
        guard lastPosition.map({ abs(target - $0) >= 1 }) ?? true,
              update(episodeID: episodeID, position: target, duration: duration,
                     completed: completed, updatedAt: updatedAt) else { return false }
        lastPosition = target
        return true
    }

    @discardableResult
    public mutating func seekSucceeded(
        playbackID: UUID, position: Double, duration: Double, updatedAt: Date = .now
    ) -> Bool {
        guard acceptsSamples, self.playbackID == playbackID, let episodeID,
              position.isFinite, position >= 0, duration.isFinite, duration > 0 else { return false }
        let target = min(position, duration)
        let completed = position >= duration
        guard update(episodeID: episodeID, position: target, duration: duration,
                     completed: completed, updatedAt: updatedAt) else { return false }
        lastPosition = target
        return true
    }

    @discardableResult
    public mutating func complete(playbackID: UUID, updatedAt: Date = .now) -> Bool {
        guard acceptsSamples, self.playbackID == playbackID, let episodeID,
              let progress = snapshot.episodes[episodeID] else { return false }
        guard update(episodeID: episodeID, position: progress.duration, duration: progress.duration,
                     completed: true, updatedAt: updatedAt) else { return false }
        lastPosition = progress.duration
        return true
    }

    private mutating func update(
        episodeID: String, position: Double, duration: Double, completed: Bool, updatedAt: Date
    ) -> Bool {
        let progress = ShortDramaEpisodeProgress(position: position, duration: duration,
                                                completed: completed, updatedAt: updatedAt)
        guard progress.isValid else { return false }
        snapshot.episodes[episodeID] = progress
        snapshot.lastEpisodeID = episodeID
        return true
    }
}
