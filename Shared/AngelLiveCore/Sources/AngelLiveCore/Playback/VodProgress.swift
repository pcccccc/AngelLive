import CryptoKit
import Foundation
import Observation

public struct VodProgressKey: Codable, Hashable, Sendable {
    public let pluginID: String
    public let workID: String

    public init(pluginID: String, workID: String) {
        self.pluginID = pluginID
        self.workID = workID
    }

    var isValid: Bool {
        VodCatalog.hasIdentity(pluginID) && VodCatalog.hasIdentity(workID)
    }

    var filename: String {
        let identity = "\(pluginID.utf8.count):\(pluginID)\(workID.utf8.count):\(workID)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

public struct VodEpisodeProgress: Codable, Equatable, Sendable {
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

    fileprivate var isValid: Bool {
        position.isFinite && position >= 0 && duration.isFinite && duration > 0
            && position <= duration && updatedAt.timeIntervalSinceReferenceDate.isFinite
    }
}

/// Display metadata for the local viewing history.
public struct VodHistoryMetadata: Codable, Equatable, Sendable {
    public let title: String
    public let posterURL: String?
    public let kind: VodWorkKind
    public let episodeID: String?
    public let episodeTitle: String?
    public let episodeNumber: Int?
    public let lastWatchedAt: Date

    public init(title: String, posterURL: String? = nil, kind: VodWorkKind, episodeID: String? = nil,
                episodeTitle: String? = nil, episodeNumber: Int? = nil, lastWatchedAt: Date = .now) {
        self.title = title
        self.posterURL = posterURL
        self.kind = kind
        self.episodeID = episodeID
        self.episodeTitle = episodeTitle
        self.episodeNumber = episodeNumber
        self.lastWatchedAt = lastWatchedAt
    }

    fileprivate var isValid: Bool { lastWatchedAt.timeIntervalSinceReferenceDate.isFinite }
}

public struct VodHistoryEntry: Identifiable, Equatable, Sendable {
    public var id: VodProgressKey { key }
    public let key: VodProgressKey
    public let lastEpisodeID: String
    public let metadata: VodHistoryMetadata
    public let progress: VodEpisodeProgress
    public var title: String { metadata.title }
    public var coverURL: String? { metadata.posterURL }
    public var episodeTitle: String? { metadata.episodeID == lastEpisodeID ? metadata.episodeTitle : nil }
    public var episodeNumber: Int? { metadata.episodeID == lastEpisodeID ? metadata.episodeNumber : nil }
    public var position: Double { progress.position }
    public var duration: Double { progress.duration }
    public var completed: Bool { progress.completed }
    public var updatedAt: Date { max(metadata.lastWatchedAt, progress.updatedAt) }
}

public struct VodProgressSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let key: VodProgressKey
    public fileprivate(set) var lastEpisodeID: String?
    public fileprivate(set) var episodes: [String: VodEpisodeProgress]
    public fileprivate(set) var historyMetadata: VodHistoryMetadata?
    public fileprivate(set) var historyHidden: Bool?

    public init(key: VodProgressKey) {
        version = 1
        self.key = key
        episodes = [:]
    }

    var isValid: Bool {
        version == 1 && key.isValid && episodes.allSatisfy { !$0.key.isEmpty && $0.value.isValid }
            && (lastEpisodeID.map { episodes[$0] != nil } ?? true)
            && (historyMetadata?.isValid ?? true)
    }
}

extension VodProgressKey: PlaybackProgressKey {}

extension VodProgressSnapshot: PlaybackProgressRecord {
    static var invalidSnapshot: any Error { VodProgressStore.StorageError.invalidSnapshot }
    var lastEpisodeCompleted: Bool { lastEpisodeID.flatMap { episodes[$0]?.completed } ?? false }
    var historyRow: VodHistoryEntry? {
        guard historyHidden != true, let metadata = historyMetadata,
              let id = lastEpisodeID, let progress = episodes[id] else { return nil }
        return VodHistoryEntry(key: key, lastEpisodeID: id, metadata: metadata, progress: progress)
    }

    mutating func setHistoryHidden(_ hidden: Bool?) { historyHidden = hidden }

    static func precedes(_ lhs: VodHistoryEntry, _ rhs: VodHistoryEntry) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.key.pluginID != rhs.key.pluginID { return lhs.key.pluginID < rhs.key.pluginID }
        return lhs.key.workID < rhs.key.workID
    }
}

@MainActor
@Observable
public final class VodProgressStore {
    public static let shared: VodProgressStore = {
        #if DEBUG
        if let root = UITestLaunchConfiguration.process?.directory {
            return VodProgressStore(directory: root.appendingPathComponent("VodProgress", isDirectory: true),
                                    write: { try $0.write(to: $1, options: .atomic) })
        }
        #endif
        return VodProgressStore()
    }()
    public enum StorageError: Error { case invalidSnapshot }

    private let storage: PlaybackProgressStorage<VodProgressSnapshot>
    public var historyEntries: [VodHistoryEntry] { storage.historyEntries }
    public var historyRevision: UInt { storage.historyRevision }
    private(set) var explicitFlushRevision: UInt = 0
    public var historyWarning: String? {
        if !storage.writeFailures.isEmpty { return "部分影视历史暂时无法保存" }
        return storage.historyReadFailed ? "部分影视历史暂时无法读取" : nil
    }

    public init(directory: URL? = nil) {
        #if os(tvOS)
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        storage = .init(directory: directory ?? base.appendingPathComponent("VodProgress", isDirectory: true))
    }

    init(directory: URL, write: @escaping (Data, URL) throws -> Void) {
        storage = .init(directory: directory, write: write)
    }

    public func load(for key: VodProgressKey) throws -> VodProgressSnapshot {
        try storage.load(key)
    }

    public func loadAsync(for key: VodProgressKey) async throws -> VodProgressSnapshot {
        try await storage.loadAsync(key)
    }

    public func updateEpisode(_ progress: VodEpisodeProgress, episodeID: String, for key: VodProgressKey,
                              historyMetadata: VodHistoryMetadata? = nil, playbackStarted: Bool = false) throws {
        guard progress.isValid, VodCatalog.hasIdentity(episodeID), historyMetadata?.isValid ?? true else {
            throw StorageError.invalidSnapshot
        }
        try storage.update(key, playbackStarted: playbackStarted) { snapshot in
            snapshot.episodes[episodeID] = progress
            snapshot.lastEpisodeID = episodeID
            if let historyMetadata { snapshot.historyMetadata = historyMetadata }
            if playbackStarted { snapshot.historyHidden = nil }
        }
    }

    /// For synchronous host callbacks. Observe historyEntries or await loadHistoryAsync for completion.
    public func loadHistory() {
        Task { await loadHistoryAsync() }
    }

    public func loadHistoryAsync() async {
        // Revisiting the catalog also discovers works added by another writer.
        await storage.loadHistory(refresh: true)
    }

    public func removeHistory(for key: VodProgressKey) throws {
        _ = try load(for: key)
        try storage.hide([key])
    }

    public func clearHistory() throws {
        try storage.clearHistory()
    }

    public func flush(for key: VodProgressKey) throws {
        try storage.flush(key, now: .now)
        explicitFlushRevision &+= 1
    }

    public func flushIfNeeded(for key: VodProgressKey, now: Date = .now) throws {
        try storage.flush(key, now: now, periodic: true)
    }

    public func flushPendingWrites() async throws {
        try await storage.flushPendingWrites()
    }

    func failedToSave(_ key: VodProgressKey) -> Bool { storage.writeFailures[key] != nil }
}

public struct VodProgressSession: Sendable {
    public private(set) var snapshot: VodProgressSnapshot
    private var playbackID: UUID?
    private var episodeID: String?
    private var readyDuration: Double?
    private var lastSample: VodEpisodeProgress?

    public init(snapshot: VodProgressSnapshot) {
        self.snapshot = snapshot
    }

    public func preferredEpisode(in episodes: [VodEpisode]) -> VodEpisode? {
        guard let index = episodes.firstIndex(where: { $0.id == snapshot.lastEpisodeID }) else {
            return episodes.first
        }
        let current = episodes[index]
        guard snapshot.episodes[current.id]?.completed == true else { return current }
        return episodes.dropFirst(index + 1).first ?? current
    }

    public mutating func start(playbackID: UUID, episodeID: String) -> Double? {
        self.playbackID = playbackID
        self.episodeID = episodeID
        readyDuration = nil
        lastSample = nil
        guard let progress = snapshot.episodes[episodeID], !progress.completed, progress.position > 0 else { return nil }
        return progress.position
    }

    @discardableResult
    public mutating func ready(playbackID: UUID, duration: Double, updatedAt: Date = .now) -> Bool {
        guard self.playbackID == playbackID, readyDuration == nil, let episodeID else { return false }
        let saved = snapshot.episodes[episodeID]
        let position = saved?.completed == false ? saved?.position ?? 0 : 0
        guard update(episodeID, position: position, duration: duration, completed: false, updatedAt: updatedAt) else {
            return false
        }
        readyDuration = duration
        return true
    }

    public mutating func invalidate() {
        playbackID = nil
        episodeID = nil
        readyDuration = nil
        lastSample = nil
    }

    @discardableResult
    public mutating func record(playbackID: UUID, position: Double, duration: Double, updatedAt: Date = .now) -> Bool {
        guard playbackID == self.playbackID, readyDuration != nil, let episodeID, lastSample?.completed != true else {
            return false
        }
        if let lastSample, abs(min(position, duration) - lastSample.position) < 1 { return false }
        return update(episodeID, position: position, duration: duration, completed: false, updatedAt: updatedAt)
    }

    @discardableResult
    public mutating func seekSucceeded(playbackID: UUID, position: Double, duration: Double,
                                      creditsStart: Double?, updatedAt: Date = .now) -> Bool {
        guard playbackID == self.playbackID, readyDuration != nil, let episodeID else { return false }
        let completed = position >= (creditsStart ?? duration)
        return update(episodeID, position: position, duration: duration, completed: completed, updatedAt: updatedAt)
    }

    @discardableResult
    public mutating func markCreditsReached(playbackID: UUID, position: Double, duration: Double,
                                           updatedAt: Date = .now) -> Bool {
        guard playbackID == self.playbackID, readyDuration != nil, let episodeID, lastSample?.completed != true else {
            return false
        }
        return update(episodeID, position: position, duration: duration, completed: true, updatedAt: updatedAt)
    }

    @discardableResult
    public mutating func complete(playbackID: UUID, updatedAt: Date = .now) -> Bool {
        guard let duration = lastSample?.duration ?? readyDuration else { return false }
        return markCreditsReached(playbackID: playbackID, position: duration, duration: duration, updatedAt: updatedAt)
    }

    private mutating func update(_ episodeID: String, position: Double, duration: Double,
                                 completed: Bool, updatedAt: Date) -> Bool {
        guard position.isFinite else { return false }
        let sample = VodEpisodeProgress(position: min(position, duration), duration: duration,
                                        completed: completed, updatedAt: updatedAt)
        guard sample.isValid else { return false }
        if let lastSample, lastSample.position == sample.position, lastSample.duration == sample.duration,
           lastSample.completed == sample.completed {
            return false
        }
        lastSample = sample
        snapshot.episodes[episodeID] = sample
        snapshot.lastEpisodeID = episodeID
        return true
    }
}
