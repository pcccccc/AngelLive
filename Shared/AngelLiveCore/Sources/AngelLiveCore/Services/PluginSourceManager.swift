//
//  PluginSourceManager.swift
//  AngelLiveCore
//
//  管理用户添加的插件源 URL，拉取远程索引，安装插件。
//

import Foundation
import Observation
import os

@Observable
public final class PluginSourceManager: @unchecked Sendable {

    public static let indexCacheTTL: TimeInterval = 900

    /// 用户保存的插件源 URL 列表
    public private(set) var sourceURLs: [String] = []

    /// 各订阅源的健康状态(按 URL 索引,仅内存,启动后由拉取索引重新填充)
    public internal(set) var sourceHealth: [String: PluginSourceHealth] = [:]

    /// 当前拉取的远程插件列表
    public private(set) var remotePlugins: [RemotePluginDisplayItem] = []

    /// 各插件在订阅源中的最新版本（按 pluginId 索引）
    public private(set) var latestRemoteItemsByPluginId: [String: LiveParseRemotePluginItem] = [:]
    @ObservationIgnored private(set) var latestCandidates: [String: RemotePluginDisplayItem] = [:]

    /// 是否正在拉取索引
    public internal(set) var isFetchingIndex: Bool = false

    /// 是否正在检查更新
    public internal(set) var isCheckingUpdates: Bool = false

    /// 正在更新中的插件 ID
    public internal(set) var updatingPluginIds: Set<String> = []

    /// Keeps update progress available across plugin management pages.
    @ObservationIgnored @MainActor
    public private(set) lazy var updateBatch = PluginUpdateBatch()

    /// Used by iOS management flows to keep explicit install progress alive
    /// independently of any one page.
    @ObservationIgnored @MainActor
    public private(set) lazy var installBatch = PluginInstallBatch()

    @ObservationIgnored @MainActor
    private(set) lazy var installationProgressStore = PluginInstallationProgressStore()

    /// Opt-in delayed removal for management hosts. Existing direct uninstall
    /// callers retain their immediate behavior.
    @ObservationIgnored @MainActor
    public private(set) lazy var deferredUninstall = PluginDeferredUninstall(
        canUninstall: { [weak self] pluginId in
            guard let self, self.installedVersion(for: pluginId) != nil else { return false }
            let isQueuedForInstall = self.installBatch.isRunning &&
                self.installBatch.pluginIds.contains(pluginId) && self.installBatch.outcomes[pluginId] == nil
            return !isQueuedForInstall && !self.updatingPluginIds.contains(pluginId) &&
                !self.remotePlugins.contains { $0.id == pluginId && $0.installState == .installing }
        },
        uninstall: { [weak self] pluginId in
            self?.uninstallPlugin(pluginId: pluginId) ?? false
        },
        uninstallAsync: { [weak self] pluginId in
            await self?.uninstallPluginAsync(pluginId: pluginId) ?? false
        }
    )

    @MainActor public var isManagementBusy: Bool {
        installBatch.isRunning || updateBatch.isRunning || isFetchingIndex || isCheckingUpdates || isInstalling ||
        installTotalCount > 0 || !updatingPluginIds.isEmpty || activeUninstalls > 0
    }

    @MainActor var activeUninstalls = 0

    /// Number of candidates in the current install-all batch.
    public internal(set) var installTotalCount: Int = 0

    /// 错误信息
    public var errorMessage: String?

    /// 每个订阅源对应的插件 ID 集合（用于删除订阅源时联动删除插件）
    var sourcePluginIds: [String: Set<String>] = [:]

    /// Successful in-memory catalogs keyed by their exact source URL. Unlike
    /// `remotePlugins`, these entries retain the concrete item from each source
    /// when multiple sources publish the same plugin identifier.
    var sourceRemotePlugins: [String: [RemotePluginDisplayItem]] = [:]

    /// A direct index lookup displays one source. Management can display the
    /// ordered union. Refreshing metadata must preserve the displayed scope.
    @ObservationIgnored var displayedSources: [String] = []
    @ObservationIgnored var sourceRefreshTask: Task<Void, Never>?
    @ObservationIgnored var sourceRefreshURLs: Set<String> = []
    @ObservationIgnored var refreshDisplaysAllSources = false
    @ObservationIgnored var sourceRefreshTokens: [String: UUID] = [:]
    @ObservationIgnored var sourceIndexFetchedAt: [String: Date] = [:]
    @ObservationIgnored let now: @MainActor () -> Date

    private struct LocalSnapshot: Sendable {
        var revision: UInt64 = 0
        var versions: [String: String?] = [:]
        var state: LiveParsePluginState?
    }

    // The lock owns only revision-tagged values. Disk reads run outside it.
    @ObservationIgnored private let localSnapshot = OSAllocatedUnfairLock(initialState: LocalSnapshot())

    @ObservationIgnored
    private let sourceURLsKey = "AngelLive.PluginSource.URLs"

    @ObservationIgnored
    private let sourcePluginIdsKey = "AngelLive.PluginSource.PluginIds"

    @ObservationIgnored
    private let sourceRevisionKey = "AngelLive.PluginSource.SyncRevision"

    @ObservationIgnored
    let updater: LiveParsePluginUpdater
    @ObservationIgnored let pluginManager: LiveParsePluginManager
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let syncSourceChanges: Bool
    @ObservationIgnored let hasInstalledPlugins: @MainActor () -> Bool

    @ObservationIgnored let indexFetchTimeout: Duration
    @ObservationIgnored let indexFetchSleep: @Sendable (Duration) async throws -> Void

    /// 安装确认请求器:由各端在 app 启动时注入。
    /// 权限扩大时必须有交互请求器明确批准。
    @ObservationIgnored
    public var consentRequester: (any PluginInstallConsentRequesting)?

    public convenience init() {
        self.init(pluginManager: LiveParsePlugins.shared, defaults: .standard)
    }

    init(
        pluginManager: LiveParsePluginManager, defaults: UserDefaults, syncSourceChanges: Bool = true,
        indexFetchTimeout: Duration = .seconds(30),
        now: @escaping @MainActor () -> Date = Date.init,
        indexFetchSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0, clock: .continuous)
        },
        hasInstalledPlugins: @escaping @MainActor () -> Bool = { PersistentSyncRetryCoordinator.shared.isPluginSyncEnabled }
    ) {
        self.pluginManager = pluginManager
        self.defaults = defaults
        self.syncSourceChanges = syncSourceChanges
        self.indexFetchTimeout = indexFetchTimeout
        self.now = now
        self.indexFetchSleep = indexFetchSleep
        self.hasInstalledPlugins = hasInstalledPlugins
        updater = LiveParsePluginUpdater(storage: pluginManager.storage, session: pluginManager.session)
        loadSourceURLs()
        loadSourcePluginIds()
    }

    // MARK: - 插件源管理

    private func loadSourceURLs() {
        var seen = Set<String>()
        sourceURLs = (defaults.stringArray(forKey: sourceURLsKey) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    @MainActor
    private func saveSourceURLs() {
        defaults.set(sourceURLs, forKey: sourceURLsKey)
        guard syncSourceChanges else { return }
        let urls = sourceURLs
        if PersistentSyncRetryCoordinator.shared.isPluginSyncEnabled {
            let revision = UInt64(max(0, defaults.integer(forKey: sourceRevisionKey))) &+ 1
            defaults.set(revision, forKey: sourceRevisionKey)
            do {
                try PersistentSyncRetryCoordinator.shared.enqueuePluginSources(
                    revision: revision,
                    digest: PersistentSyncRetryCoordinator.pluginSourceDigest(urls)
                )
                Task { @MainActor [weak self] in
                    do {
                        try await PersistentSyncRetryCoordinator.shared.flush()
                    } catch {
                        self?.errorMessage = SyncError.from(error).displayText
                    }
                }
            } catch {
                errorMessage = SyncError.from(error).displayText
            }
        } else {
            // 未安装插件时仅同步一次，不加入持久重试队列。
            Task {
                await PluginSourceSyncService.syncToCloudStatic(sourceURLs: urls)
            }
        }
    }

    /// 从 UserDefaults 恢复 source→pluginId 映射,用于源不可达时仍能联动卸载插件。
    private func loadSourcePluginIds() {
        let raw = defaults.dictionary(forKey: sourcePluginIdsKey) as? [String: [String]] ?? [:]
        sourcePluginIds = raw.mapValues { Set($0) }
    }

    func saveSourcePluginIds() {
        let serialized = sourcePluginIds.mapValues { Array($0) }
        defaults.set(serialized, forKey: sourcePluginIdsKey)
    }

    @MainActor
    public func addSource(_ urlString: String) {
        persistSourceIfNeeded(urlString)
    }

    @MainActor
    func persistSourceIfNeeded(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sourceURLs.contains(trimmed) else { return }
        sourceURLs.append(trimmed)
        sourcePluginIds[trimmed] = sourcePluginIds[trimmed] ?? Set<String>()
        if sourceHealth[trimmed] == nil {
            sourceHealth[trimmed] = .unknown
        }
        saveSourceURLs()
        saveSourcePluginIds()
    }

    @MainActor
    public func removeSource(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        detachSource(trimmed)
        publishCatalogs()
    }

    @MainActor
    func detachSource(_ trimmed: String) {
        sourceURLs.removeAll { $0 == trimmed }
        sourcePluginIds.removeValue(forKey: trimmed)
        sourceRemotePlugins.removeValue(forKey: trimmed)
        sourceHealth.removeValue(forKey: trimmed)
        sourceRefreshTokens.removeValue(forKey: trimmed)
        sourceIndexFetchedAt.removeValue(forKey: trimmed)
        sourceRefreshURLs.remove(trimmed)
        displayedSources.removeAll { $0 == trimmed }
        saveSourceURLs()
        saveSourcePluginIds()
    }

    // MARK: - 版本与更新状态

    public func installedVersion(for pluginId: String) -> String? {
        while true {
            let revision = LiveParsePluginStorage.currentMutationRevision
            if let cached = localSnapshot.withLock({ $0.revision == revision ? $0.versions[pluginId] : nil }) {
                return cached
            }
            let version = pluginManager.storage.listInstalledVersions(pluginId: pluginId)
                .map(\.lastPathComponent)
                .filter { !$0.isEmpty }
                .sorted { semverCompare($0, $1) > 0 }
                .first
            let isCurrent = localSnapshot.withLock {
                guard revision == LiveParsePluginStorage.currentMutationRevision else { return false }
                if $0.revision != revision { $0 = LocalSnapshot(revision: revision) }
                $0.versions[pluginId] = .some(version)
                return true
            }
            if isCurrent { return version }
        }
    }

    func storedPluginState() -> LiveParsePluginState {
        while true {
            let revision = LiveParsePluginStorage.currentMutationRevision
            if let cached = localSnapshot.withLock({ $0.revision == revision ? $0.state : nil }) { return cached }
            let state = pluginManager.storage.loadState()
            let isCurrent = localSnapshot.withLock {
                guard revision == LiveParsePluginStorage.currentMutationRevision else { return false }
                if $0.revision != revision { $0 = LocalSnapshot(revision: revision) }
                $0.state = state
                return true
            }
            if isCurrent { return state }
        }
    }

    func publishCatalogs(state: LiveParsePluginState? = nil) {
        // The first displayed source owns a duplicate ID. Use its same observable
        // item for scoped installs, progress and the verified manifest declaration.
        var seen = Set<String>()
        remotePlugins = displayedSources.flatMap { sourceRemotePlugins[$0] ?? [] }
            .filter { seen.insert($0.id).inserted }

        // Start from the current snapshots so same-version republishes replace
        // old metadata without changing source priority between equal versions.
        var latest: [String: RemotePluginDisplayItem] = [:]
        let approvals = (state ?? storedPluginState()).plugins
        let subscribedPublishers = Set(sourceURLs.map(LiveParsePluginStorage.publisherIdentity))
        let sources = sourceURLs + displayedSources.filter { !sourceURLs.contains($0) }
        for source in sources {
            guard case .healthy = sourceHealth[source] else { continue }
            let normalized = LiveParsePluginStorage.normalizedSourceURL(source)
            let publisher = LiveParsePluginStorage.publisherIdentity(for: source)
            for entry in sourceRemotePlugins[source] ?? [] {
                let boundSource = approvals[entry.id]?.sourceURL
                if let boundPublisher = boundSource.map(LiveParsePluginStorage.publisherIdentity),
                   subscribedPublishers.contains(boundPublisher),
                   publisher != boundPublisher {
                    continue
                }
                if let existing = latest[entry.id] {
                    let comparison = semverCompare(existing.item.version, entry.item.version)
                    if comparison > 0 { continue }
                    if comparison == 0 {
                        let existingMatchesExactBound = existing.sourceURL.map(LiveParsePluginStorage.normalizedSourceURL) == boundSource
                        let incomingMatchesExactBound = normalized == boundSource
                        if existingMatchesExactBound || !incomingMatchesExactBound { continue }
                    }
                }
                latest[entry.id] = entry
            }
        }
        latestCandidates = latest
        latestRemoteItemsByPluginId = latest.mapValues(\.item)
    }
}
