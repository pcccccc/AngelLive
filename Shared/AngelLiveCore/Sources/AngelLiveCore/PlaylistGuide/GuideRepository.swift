import Foundation

/// 共享只读入口。开始监听后只使用明确启用的已缓存目录，不触发 M3U 加载或线路探测。
public actor GuideRepository: GuideReading {
    public static let shared = GuideRepository(
        directory: URL.cachesDirectory.appendingPathComponent("PlaylistGuide", isDirectory: true),
        download: GuideDownload(), instances: .shared, settings: .shared, platform: .shared,
        bindingDirectory: URL.applicationSupportDirectory.appendingPathComponent("PlaylistGuideBindings")
    )

    private let directory: URL
    private let instances: PlaylistInstanceStore?
    private let settings: GuideSettingsStore?
    private let platform: PlaylistPlatformService?
    private let coordinator: GuideRefreshCoordinator
    private let readers: [GuideReader]
    private var sources: [String: GuideSource] = [:]
    private var observation: [Task<Void, Never>] = []
    private var automatic: Task<Void, Never>?
    private var revision = UUID()
    private var rebuilding = UUID()
    private var active = true
    private var paused = false
    private var privacy: GuidePrivacy?
    private var privacyOwner: String?
    private var bindings: ChannelBindingOverrideStore

    init(directory: URL, download: any GuideDownloading, instances: PlaylistInstanceStore? = nil,
         settings: GuideSettingsStore? = nil, platform: PlaylistPlatformService? = nil, bindingDirectory: URL? = nil) {
        bindings = ChannelBindingOverrideStore(directory: bindingDirectory)
        self.directory = directory
        self.instances = instances
        self.settings = settings
        self.platform = platform
        coordinator = GuideRefreshCoordinator(directory: directory, download: download)
        readers = [GuideReader(directory: directory), GuideReader(directory: directory)]
    }

    deinit {
        for task in observation { task.cancel() }
        automatic?.cancel()
    }

    /// 在宿主启动时接入一次。恢复应用、进入列表或主动刷新均可再次检查到期状态。
    public func start() async throws {
        guard observation.isEmpty, let platform else {
            try await reload()
            return
        }
        let events = await platform.catalogChanges()
        guard observation.isEmpty else { return }
        observation.append(Task { [weak self] in
            for await _ in events { await self?.reloadAfterChange() }
        })
        for name in [Notification.Name.playlistInstancesDidChange, .playlistGuideSettingsDidChange,
                     .init("UIApplicationDidBecomeActiveNotification"), .init("NSApplicationDidBecomeActiveNotification"),
                     .init("UIApplicationDidEnterBackgroundNotification"), .init("NSApplicationDidResignActiveNotification")] {
            let notifications = NotificationCenter.default.notifications(named: name).map { _ in () }
            observation.append(Task { [weak self] in
                for await _ in notifications { await self?.received(name) }
            })
        }
        try await reload()
    }

    private func received(_ name: Notification.Name) async {
        if name.rawValue.contains("Background") || name.rawValue.contains("ResignActive") {
            active = false
            automatic?.cancel()
            return
        }
        if name.rawValue.contains("BecomeActive") { active = true }
        await reloadAfterChange()
    }

    private func reloadAfterChange() async {
        do { try await reload() }
        catch is CancellationError {}
        catch { Logger.warning("Guide directory reload deferred", category: .general) }
    }

    public func reload() async throws {
        try await reload(refreshDue: true)
    }

    private func reload(refreshDue: Bool) async throws {
        guard !paused, let instances, let settings, let platform else { return }
        let stamp = UUID()
        rebuilding = stamp
        _ = await instances.warmUp()
        guard let playlists = instances.snapshot() else { throw GuideSettingsError.unavailable }
        let snapshot: GuideSettingsSnapshot
        do { snapshot = try await settings.authorizedSnapshot() }
        catch {
            if stamp == rebuilding { try await replace([:]) }
            throw error
        }
        guard stamp == rebuilding, !paused else { return }
        if !snapshot.settings.values.contains(where: \.enabled) {
            try await replace([:])
            return
        }
        let owner = await settings.verifiedOwner ?? "local"
        guard stamp == rebuilding, !paused else { return }
        if privacy == nil || owner != privacyOwner {
            let current = try await settings.currentPrivacy()
            guard stamp == rebuilding, !paused else { return }
            privacy = current
            privacyOwner = owner
        }
        guard let privacy else { throw GuideSettingsError.unavailable }
        var registry = GuideSourceRegistry(privacy: privacy)
        for instance in playlists.instances {
            guard let config = snapshot.settings[instance.id], config.enabled,
                  let catalog = await platform.cachedCatalog(instanceID: instance.id, publish: false) else { continue }
            guard stamp == rebuilding, !paused else { return }
            registry.include(catalog, settings: config)
        }
        guard stamp == rebuilding, !paused else { return }
        try await replace(registry.sources)
        if refreshDue, active, !paused, stamp == rebuilding { refreshIfDue() }
    }

    @discardableResult
    func replace(_ new: [String: GuideSource]) async throws -> [String: Set<String>] {
        guard !paused else { throw GuideIssue.obsolete }
        revision = UUID()
        do {
            sources = try bindings.applying(to: new)
        } catch {
            sources = [:]
            try await coordinator.replace([:])
            throw error
        }
        return try await coordinator.replace(sources)
    }

    public func searchChannels(instanceID: UUID, sourceKey: String, query: String, limit: Int = 30,
                               cursor: GuideChannelCursor? = nil, at date: Date = .now) async throws -> GuideChannelPage {
        guard !paused, let source = eligible(instanceID).first(where: { $0.key == sourceKey }) else {
            throw GuideIssue.obsolete
        }
        let stamp = revision
        let page = try await readers[1].search(instanceID: instanceID, source: source, query: query,
                                               limit: limit, cursor: cursor, date: date)
        guard !paused, stamp == revision else { throw GuideIssue.obsolete }
        return page
    }

    public func applyManualBinding(for key: ChannelKey, sourceKey: String, xmlChannelID: String,
                                   at date: Date = .now, onApplied: (@Sendable () -> Void)? = nil) async throws {
        guard !xmlChannelID.isEmpty, xmlChannelID.utf8.count <= 512,
              !xmlChannelID.contains("\0") else { throw GuideSettingsError.invalidSettings }
        try await edit(key, choice: .manual(sourceKey: sourceKey, xmlChannelID: xmlChannelID), at: date, onApplied: onApplied)
    }

    public func clearManualBinding(for key: ChannelKey) async throws {
        try await edit(key, choice: .automatic, at: .now)
    }

    public func setChannelUnbound(_ key: ChannelKey) async throws {
        try await edit(key, choice: .unbound, at: .now)
    }

    /// 即使改名导致 roomID 消失，也可在管理页看到需要重新选择的原房间。
    public func staleBindings(instanceID: UUID) throws -> [ChannelKey] {
        guard !paused, let source = eligible(instanceID).first, let member = source.members[instanceID] else { return [] }
        return try bindings.load(instanceID, privacy: source.privacy).compactMap { room, entry in
            guard entry.choice != .automatic,
                  member.fingerprints[room] == nil || member.overrides[room]?.stale == true else { return nil }
            return ChannelKey(scope: source.privacy.scope, instanceID: instanceID, roomID: room)
        }
    }

    private func edit(_ key: ChannelKey, choice: ChannelBindingOverride, at date: Date,
                      onApplied: (@Sendable () -> Void)? = nil) async throws {
        if settings != nil { try await reload(refreshDue: false) }
        let enabled = eligible(key.instanceID)
        guard !paused, let source = enabled.first, source.privacy.scope == key.scope,
              let member = source.members[key.instanceID] else { throw GuideIssue.obsolete }
        if case .manual(let target, _) = choice, !enabled.contains(where: { $0.key == target }) {
            throw GuideIssue.accessDenied
        }
        var saved = try bindings.load(key.instanceID, privacy: source.privacy)
        if let channel = member.catalog.channels.first(where: { $0.roomID == key.roomID }), !channel.identityCollision {
            saved[key.roomID] = .init(channel, member: member, privacy: source.privacy, choice: choice)
        } else if choice == .automatic, saved[key.roomID] != nil {
            saved[key.roomID] = nil
        } else { throw GuideIssue.obsolete }
        try Task.checkCancellation()
        try bindings.save(saved, id: key.instanceID, privacy: source.privacy)
        rebuilding = UUID()
        let missing = try await replace(sources)
        // 本地配置与索引已提交，界面无需等待后续节目下载。
        onApplied?()
        // 清库或查询后换代时旧验证头也不可用。失败仍保留选择，不在后续读取时重复强刷。
        if case .manual(let target, _) = choice, missing[target]?.contains(key.roomID) ?? true,
           sources[target]?.members[key.instanceID]?.overrides[key.roomID] == saved[key.roomID] {
            try await coordinator.refresh(target, automatic: false, date: date, unconditional: true)
        }
    }

    /// 索引被清空时仍可展示用户保存的模式，不能把待重建当成自动匹配或绑定失效。
    public func savedBinding(for key: ChannelKey) -> BindingDiagnostics? {
        guard !paused, let source = eligible(key.instanceID).first, source.privacy.scope == key.scope,
              let member = source.members[key.instanceID], let entry = member.overrides[key.roomID] else { return nil }
        let reason: BindingReason
        if entry.stale { reason = .needsRebind }
        else {
            switch entry.choice {
            case .automatic: return nil
            case .unbound: reason = .unbound
            case .manual: reason = .pendingImport
            }
        }
        return BindingDiagnostics(choice: entry.choice, confidence: .unmatched, reason: reason,
                                  matchedSourceKey: nil, matchedXMLChannelID: nil)
    }

    public func channelKey(instanceID: UUID, roomID: String) -> ChannelKey? {
        guard let source = sources.values.first(where: { $0.members[instanceID]?.fingerprints[roomID] != nil }) else {
            return nil
        }
        return ChannelKey(scope: source.privacy.scope, instanceID: instanceID, roomID: roomID)
    }

    public func channelKeys(for rooms: [UUID: Set<String>]) -> [ChannelKey] {
        rooms.flatMap { id, roomIDs in roomIDs.compactMap { channelKey(instanceID: id, roomID: $0) } }
    }

    public func refreshIfDue(at date: Date = .now) {
        guard active, !paused else { return }
        let keys = Array(sources.keys)
        automatic?.cancel()
        automatic = Task(priority: .utility) { [coordinator] in
            for key in keys {
                if Task.isCancelled { return }
                do { try await coordinator.refresh(key, automatic: true, date: date) }
                catch { continue } // 各源失败状态由协调器独立发布。
            }
        }
    }

    public func refresh(sourceKey: String, at date: Date = .now) async throws {
        guard !paused, sources[sourceKey] != nil else { throw GuideIssue.obsolete }
        try await coordinator.refresh(sourceKey, automatic: false, date: date)
    }

    public func cancel(sourceKey: String) async { await coordinator.cancel(sourceKey) }
    public func changes() async -> AsyncStream<GuideChange> { await coordinator.changes() }

    private func eligible(_ id: UUID) -> [GuideSource] {
        sources.values.filter { source in
            guard let member = source.members[id] else { return false }
            if let instances {
                guard let instance = instances.instance(id: id),
                      PlaylistGuideCandidate.digest(instance.sourceURL) == member.catalog.sourceRevision else { return false }
            }
            return true
        }.sorted { ($0.members[id]?.priority ?? .max) < ($1.members[id]?.priority ?? .max) }
    }

    public func nowNext(keys: [ChannelKey], at date: Date = .now) async throws -> [ChannelKey: GuideNowNext] {
        guard !paused else { return [:] }
        let stamp = revision
        let ids = Set(keys.map(\.instanceID))
        var allowed = Set<UUID>()
        var unique: [String: GuideSource] = [:]
        for id in ids {
            for candidate in eligible(id) {
                allowed.insert(id)
                unique[candidate.key] = candidate
            }
        }
        let authorizedKeys = keys.filter { allowed.contains($0.instanceID) }
        let candidates = Array(unique.values)
        let failed = await coordinator.failedKeys()
        guard stamp == revision, !paused else { return [:] }
        let values = try await readers[0].nowNext(authorizedKeys, date: date, sources: candidates, failed: failed)
        return stamp == revision && !paused ? values : [:]
    }

    /// L4 获得取图授权后才调用。重新核验当前绑定与代次，外域须另行明确授权。
    public func channelLogoURL(for value: GuideNowNext, allowExternalHost: Bool = false) async throws -> URL? {
        guard !paused, value.logoReference != nil else { return nil }
        let stamp = revision
        let url = try await readers[0].currentLogo(for: value, sources: eligible(value.key.instanceID),
                                                   allowExternalHost: allowExternalHost)
        return stamp == revision && !paused ? url : nil
    }

    /// 只解封当前绑定、当前档的节目图。地址和请求头不会写入展示数据。
    public func programmePosterURL(for identity: PreviewIdentity, programme: GuideProgramme,
                                   settings: PlaylistPreviewSettings, at date: Date = .now) async throws -> URL? {
        try await programmePosterRequest(for: identity, programme: programme, settings: settings, at: date)?.url
    }

    public func programmePosterRequest(for identity: PreviewIdentity, programme: GuideProgramme,
                                       settings: PlaylistPreviewSettings, at date: Date = .now) async throws
        -> (url: URL, isExternal: Bool)? {
        guard settings.useProgrammePosters, !paused, let reference = programme.iconReference,
              let latest = try await nowNext(keys: [identity.key], at: date)[identity.key],
              latest.match.isBound, latest.current == programme, let source = sources[latest.sourceKey],
              let member = source.members[identity.key.instanceID],
              source.privacy.scope == identity.key.scope else { return nil }
        if let instances {
            guard let current = instances.instance(id: member.catalog.instanceID),
                  source.privacy.key([current.sourceURL]) == identity.sourceRevision else { return nil }
        }
        let plain = try source.privacy.open(reference, context: latest.sourceKey + latest.generation)
        guard let url = PlaylistGuideCandidate.normalized(plain) else { return nil }
        let external = url.host != source.url.host || url.scheme != source.url.scheme || url.port != source.url.port
        guard settings.allowExternalPosterDomains || !external else { return nil }
        return (url, external)
    }

    public func schedule(key: ChannelKey, interval: DateInterval, cursor: GuideCursor? = nil) async throws -> GuideSchedule {
        guard !paused else { throw GuideIssue.obsolete }
        let stamp = revision
        let page = try await readers[1].schedule(key, interval: interval, cursor: cursor, sources: eligible(key.instanceID))
        guard stamp == revision, !paused else { throw GuideIssue.obsolete }
        return page
    }

    public func sourceStatus(instanceID: UUID) async throws -> [GuideSourceStatus] {
        guard !paused else { return [] }
        let stamp = revision
        let states = try await readers[1].status(instanceID: instanceID, sources: eligible(instanceID))
        let result = await coordinator.annotate(states)
        return stamp == revision && !paused ? result : []
    }

    public func summary(instanceID: UUID) async throws -> GuideSummary {
        guard !paused else { return GuideSummary() }
        let stamp = revision
        var result = try await readers[1].summary(instanceID: instanceID, sources: eligible(instanceID))
        result.sources = await coordinator.annotate(result.sources)
        return stamp == revision && !paused ? result : GuideSummary()
    }

    public func cacheBytes() -> Int64 { CacheMaintenanceService.directorySize(at: directory) }

    public func clearCache() async throws {
        guard !paused else { throw GuideIssue.obsolete }
        paused = true
        rebuilding = UUID()
        revision = UUID()
        automatic?.cancel()
        await coordinator.stop()
        for reader in readers { await reader.close() }
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            paused = false
            await coordinator.resume()
            throw error
        }
        paused = false
        await coordinator.resume()
    }
}
