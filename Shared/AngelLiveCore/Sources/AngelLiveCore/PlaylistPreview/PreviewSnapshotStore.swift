import Foundation

/// 任务与开关在同一个 actor 上登记，避免观察流尚未送达时继续拉流或发布旧图。
public actor PreviewSnapshotStore: WatchedSnapshotReading {
    public static let shared = PreviewSnapshotStore(
        directory: URL.cachesDirectory.appendingPathComponent("PlaylistPreviewSnapshots", isDirectory: true),
        persist: true
    )
    private struct Slot: Hashable {
        let key: ChannelKey
        let kind: PreviewSnapshotKind
    }
    private struct Job {
        let id: UUID
        let task: Task<Bool, Error>
    }
    private let disk: PreviewSnapshotDisk
    private var jobs: [Slot: Job] = [:]
    private var observers: [UUID: AsyncStream<PreviewChange>.Continuation] = [:]
    private var pauses: Set<UUID> = []
    private let defaults: UserDefaults?
    private static let preference = "PlaylistPreviewSettings.v1"
    private var settings: PlaylistPreviewSettings
    private var generation: UInt64 = 0

    init(directory: URL, limit: Int64 = PreviewSnapshotDisk.defaultLimit, privacy: GuidePrivacy? = nil,
         persist: Bool = false, suite: String? = nil) {
        disk = PreviewSnapshotDisk(directory: directory, limit: limit, privacy: privacy)
        let defaults = persist ? UserDefaults(suiteName: suite) : nil
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.preference) {
            settings = (try? JSONDecoder().decode(PlaylistPreviewSettings.self, from: data)) ??
                .init(saveWatchSnapshots: false, useProgrammePosters: false)
        } else { settings = .init() }
    }

    public var state: PreviewSettingsState {
        .init(settings: settings, purgeGeneration: generation, paused: !pauses.isEmpty)
    }

    public func changes() -> AsyncStream<PreviewChange> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PreviewChange>.makeStream(bufferingPolicy: .bufferingNewest(64))
        observers[id] = continuation
        continuation.yield(.settings(state))
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func send(_ change: PreviewChange) {
        for stream in observers.values {
            if case .dropped = stream.yield(change) { stream.yield(.settings(state)) }
        }
    }

    public func updateSettings(_ new: PlaylistPreviewSettings) async throws {
        let old = settings
        defaults?.set(try JSONEncoder().encode(new), forKey: Self.preference)
        settings = new
        let stopping = jobs.filter { slot, _ in
            !new.allows(slot.kind) || (slot.kind == .liveStreamFrame && old.liveStreamPreviewMode != new.liveStreamPreviewMode)
        }
        for job in stopping.values { job.task.cancel() }
        send(.settings(state))
        if !new.saveWatchSnapshots { try disk.clear(.watchSnapshot) }
        for job in stopping.values { _ = await job.task.result }
    }

    public func snapshot(for identity: PreviewIdentity, kind: PreviewSnapshotKind,
                         programme: DateInterval? = nil, at now: Date = .now) throws -> PreviewSnapshot? {
        guard pauses.isEmpty, settings.allows(kind) else { return nil }
        return try disk.read(identity, kind: kind, programme: programme, now: now, generation: generation)
    }

    public func cachedSnapshot(for identity: PreviewIdentity) throws -> PreviewCandidate? {
        try snapshot(for: identity, kind: .watchSnapshot)?.candidate
    }

    /// 只在许可仍有效时调用生产者。生产者负责关闭资源后才返回。
    @discardableResult
    public func capture(_ identity: PreviewIdentity, kind: PreviewSnapshotKind, programme: DateInterval? = nil,
                        generation: UInt64, capturedAt: Date = .now,
                        produce: @escaping @Sendable () async throws -> PreviewImage?) async throws -> Bool {
        try Task.checkCancellation()
        let slot = Slot(key: identity.key, kind: kind)
        guard self.generation == generation, pauses.isEmpty, settings.allows(kind), jobs[slot] == nil else { return false }
        if kind == .liveStreamFrame, try snapshot(for: identity, kind: .watchSnapshot, programme: programme) != nil {
            return false
        }
        let id = UUID()
        let task = Task(priority: .utility) {
            defer { if jobs[slot]?.id == id { jobs[slot] = nil } }
            try Task.checkCancellation()
            guard let image = try await produce() else { return false }
            try Task.checkCancellation()
            guard self.generation == generation, pauses.isEmpty, settings.allows(kind), jobs[slot]?.id == id,
                  try disk.write(image, for: identity, kind: kind, programme: programme,
                                 capturedAt: capturedAt, now: .now) else { return false }
            if kind == .watchSnapshot { jobs[Slot(key: identity.key, kind: .liveStreamFrame)]?.task.cancel() }
            send(.captured(identity, kind))
            return true
        }
        jobs[slot] = Job(id: id, task: task)
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    public func cancel(_ key: ChannelKey, kind: PreviewSnapshotKind) {
        jobs[Slot(key: key, kind: kind)]?.task.cancel()
    }

    func cancelCaptures(instanceID: UUID?) {
        for (slot, job) in jobs where instanceID == nil || slot.key.instanceID == instanceID {
            job.task.cancel()
        }
    }

    public func cacheBytes() -> Int64 { disk.size() }

    func pause() async -> UUID {
        let id = UUID()
        pauses.insert(id)
        generation &+= 1
        let stopping = jobs
        for job in stopping.values { job.task.cancel() }
        send(.settings(state))
        for job in stopping.values { _ = await job.task.result }
        return id
    }

    func resume(_ id: UUID) {
        pauses.remove(id)
        send(.settings(state))
    }

    func deleteWhilePaused() throws {
        guard !pauses.isEmpty else { throw GuideIssue.obsolete }
        try disk.clear()
        send(.removed(nil))
    }

    public func clearCache() async throws {
        let token = await pause()
        defer { resume(token) }
        try deleteWhilePaused()
    }

    public func remove(scope: String, instanceID: UUID? = nil) async throws {
        let token = await pause()
        defer { resume(token) }
        try disk.clear(scope: scope, instanceID: instanceID)
        send(.removed(instanceID))
    }
}
