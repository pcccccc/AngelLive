//
//  PluginSourceManager.swift
//  AngelLiveCore
//
//  管理用户添加的插件源 URL，拉取远程索引，安装插件。
//

import Foundation
import Observation
import os

/// 单个插件的安装状态
public enum PluginInstallState: Equatable, Sendable {
    case notInstalled
    case installing
    case installed
    case failed(String)
}

/// 远程插件在目录/订阅内容界面中应呈现的统一操作状态。
/// 三端都通过这个状态决定显示“安装”还是“更新”，避免各自判断产生分歧。
public enum RemotePluginCatalogActionState: Equatable, Sendable {
    case install
    case installing
    case update
    case updating
    case installed
    case failed(String)

    public static func resolve(
        installState: PluginInstallState,
        isInstalled: Bool,
        hasUpdate: Bool,
        isUpdating: Bool
    ) -> Self {
        if isUpdating {
            return .updating
        }
        // 远程索引刚刷新时 displayItem 可能仍是旧的 `.installed` / `.notInstalled`,
        // 更新资格应以真实安装版本和最新远程版本为准。
        if isInstalled, hasUpdate {
            return .update
        }

        switch installState {
        case .installing:
            return .installing
        case .failed(let message):
            return .failed(message)
        case .installed:
            return .installed
        case .notInstalled:
            return isInstalled ? .installed : .install
        }
    }
}

/// 单个订阅源的健康状态
public enum PluginSourceInputResult: Equatable, Sendable {
    /// 作为插件源添加（或重新加载）的地址。
    case sources([String])
    /// 地址内容是 m3u 播放列表。
    case playlist(url: String)
}

public enum PluginSourceHealth: Equatable, Sendable {
    /// 刚添加,还没拉取过索引
    case unknown
    /// 正在拉取索引
    case checking
    /// 拉取成功,带插件数量
    case healthy(pluginCount: Int)
    /// 拉取失败,带原因(可重试)
    case failed(String)

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// 带安装状态的远程插件条目
@Observable
public final class RemotePluginDisplayItem: Identifiable, @unchecked Sendable {
    public let item: LiveParseRemotePluginItem
    fileprivate let sourceURL: String?
    public var installState: PluginInstallState {
        get { archive.installState }
        set { archive.installState = newValue }
    }
    public var requiresLogin: Bool { item.requiresLogin || archive.manifestRequiresLogin }

    // A metadata-only refresh can replace a row during staging. Both snapshots
    // must observe the same cancellation, activation and verified declaration.
    @Observable fileprivate final class ArchiveState {
        var installState: PluginInstallState = .notInstalled
        var manifestRequiresLogin = false
    }
    fileprivate let archive: ArchiveState

    public var id: String { item.pluginId }
    public var displayName: String {
        let name = item.platformName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? id : name
    }

    public convenience init(item: LiveParseRemotePluginItem) {
        self.init(item: item, sourceURL: nil, archive: ArchiveState())
    }

    fileprivate init(item: LiveParseRemotePluginItem, sourceURL: String?, archive: ArchiveState) {
        self.item = item
        self.sourceURL = sourceURL
        self.archive = archive
    }
}

@Observable
public final class PluginSourceManager: @unchecked Sendable {

    /// 用户保存的插件源 URL 列表
    public private(set) var sourceURLs: [String] = []

    /// 各订阅源的健康状态(按 URL 索引,仅内存,启动后由拉取索引重新填充)
    public private(set) var sourceHealth: [String: PluginSourceHealth] = [:]

    /// 当前拉取的远程插件列表
    public private(set) var remotePlugins: [RemotePluginDisplayItem] = []

    /// 各插件在订阅源中的最新版本（按 pluginId 索引）
    public private(set) var latestRemoteItemsByPluginId: [String: LiveParseRemotePluginItem] = [:]
    @ObservationIgnored private var latestCandidates: [String: RemotePluginDisplayItem] = [:]

    /// 是否正在拉取索引
    public private(set) var isFetchingIndex: Bool = false

    /// 是否正在检查更新
    public private(set) var isCheckingUpdates: Bool = false

    /// 正在更新中的插件 ID
    public private(set) var updatingPluginIds: Set<String> = []

    /// Used only by FullUI management pages; legacy ShellUI operations retain
    /// their existing entry points and presentation.
    @ObservationIgnored @MainActor
    public private(set) lazy var updateBatch = PluginUpdateBatch()

    /// Used by iOS management flows to keep explicit install progress alive
    /// independently of any one page.
    @ObservationIgnored @MainActor
    public private(set) lazy var installBatch = PluginInstallBatch()

    @ObservationIgnored @MainActor
    private lazy var installationProgressStore = PluginInstallationProgressStore()

    @MainActor public func installationProgress(for pluginId: String) -> PluginInstallationProgress? {
        installationProgressStore.values[pluginId]
    }

    /// The number of queued and active FullUI installs or updates.
    @MainActor public var activeInstallationCount: Int {
        installBatch.remainingCount + updateBatch.remainingCount
    }

    @MainActor public func isPendingInstallation(for pluginId: String) -> Bool {
        installBatch.isPending(pluginId) || updateBatch.isPending(pluginId)
    }

    @MainActor public func isWaitingForInstallation(for pluginId: String) -> Bool {
        isPendingInstallation(for: pluginId)
            && installBatch.currentPluginId != pluginId
            && updateBatch.currentPluginId != pluginId
            && installationProgress(for: pluginId) == nil
    }

    @MainActor public var activeBatchTotalCount: Int {
        if updateBatch.isRunning { return updateBatch.pluginIds.count }
        return installBatch.isRunning ? installBatch.pluginIds.count : 0
    }

    @MainActor public var activeBatchCompletedCount: Int {
        if updateBatch.isRunning { return updateBatch.outcomes.count }
        return installBatch.isRunning ? installBatch.outcomes.count : 0
    }

    @MainActor public var activeBatchCurrentPluginId: String? {
        if updateBatch.isRunning { return updateBatch.currentPluginId }
        return installBatch.isRunning ? installBatch.currentPluginId : nil
    }

    @MainActor public var activeBatchProgressFraction: Double {
        let total = activeBatchTotalCount
        guard total > 0 else { return 0 }
        let pendingIds: [String]
        if updateBatch.isRunning {
            pendingIds = updateBatch.pluginIds.filter { updateBatch.outcomes[$0] == nil }
        } else {
            pendingIds = installBatch.pluginIds.filter { installBatch.outcomes[$0] == nil }
        }
        let currentId = activeBatchCurrentPluginId
        var units = Double(activeBatchCompletedCount)
        for id in pendingIds {
            switch installationProgress(for: id) {
            case .downloading(let fraction): units += 0.08 + 0.72 * min(1, max(0, fraction ?? 0.15))
            case .verifyingAndExtracting: units += 0.86
            case .activating: units += 0.95
            case nil: units += id == currentId ? 0.04 : 0
            }
        }
        return min(1, max(0, units / Double(total)))
    }

    @MainActor public var activeBatchStageDescription: String {
        if installBatch.isRunning && installBatch.isAwaitingConsent { return "等待确认登录插件…" }
        guard let id = activeBatchCurrentPluginId else {
            return updateBatch.isRunning ? "正在准备更新…" : "正在准备安装…"
        }
        let name = installBatch.displayNames[id] ?? managementDisplayName(for: id)
        switch installationProgress(for: id) {
        case .downloading(let fraction?):
            let percent = Int((min(1, max(0, fraction)) * 100).rounded())
            return "正在下载 \(name)（\(percent)%）"
        case .downloading(nil): return "正在下载 \(name)…"
        case .verifyingAndExtracting: return "正在校验和解压 \(name)…"
        case .activating: return "正在启用 \(name)…"
        case nil: return updateBatch.isRunning ? "正在准备更新 \(name)…" : "正在准备安装 \(name)…"
        }
    }

    @MainActor public func cancelInstallation(pluginId: String) {
        installBatch.cancel(pluginId)
        updateBatch.cancel(pluginId)
    }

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

    @MainActor public var pendingUninstallPluginId: String? {
        deferredUninstall.pendingUninstallPluginId
    }

    @MainActor public var pendingUninstallDeadline: Date? {
        deferredUninstall.pendingUninstallDeadline
    }

    @MainActor @discardableResult
    public func stageUninstall(pluginId: String) -> Bool {
        deferredUninstall.stageUninstall(pluginId: pluginId)
    }

    @MainActor
    public func undoPendingUninstall() {
        deferredUninstall.undoPendingUninstall()
    }

    @MainActor @discardableResult
    public func commitPendingUninstall() -> Bool {
        deferredUninstall.commitPendingUninstall()
    }

    @MainActor @discardableResult
    public func commitPendingUninstallAsync() async -> Bool {
        await deferredUninstall.commitPendingUninstallAsync()
    }

    @MainActor public var isManagementBusy: Bool {
        installBatch.isRunning || updateBatch.isRunning || isFetchingIndex || isCheckingUpdates || isInstalling ||
        installTotalCount > 0 || !updatingPluginIds.isEmpty || activeUninstalls > 0
    }

    @MainActor private var activeUninstalls = 0

    /// Legacy ShellUI automatic installation count. FullUI uses activeInstallationCount.
    @MainActor public var installCompletedCount: Int {
        installTotalCount > 0 ? installBatch.outcomes.count : 0
    }

    /// Legacy ShellUI automatic installation total. FullUI uses activeInstallationCount.
    public private(set) var installTotalCount: Int = 0

    /// 错误信息
    public var errorMessage: String?

    /// 每个订阅源对应的插件 ID 集合（用于删除订阅源时联动删除插件）
    private var sourcePluginIds: [String: Set<String>] = [:]

    /// Successful in-memory catalogs keyed by their exact source URL. Unlike
    /// `remotePlugins`, these entries retain the concrete item from each source
    /// when multiple sources publish the same plugin identifier.
    private var sourceRemotePlugins: [String: [RemotePluginDisplayItem]] = [:]

    /// A direct index lookup displays one source. Management can display the
    /// ordered union. Refreshing metadata must preserve the displayed scope.
    @ObservationIgnored private var displayedSources: [String] = []
    @ObservationIgnored private var sourceRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var sourceRefreshURLs: Set<String> = []
    @ObservationIgnored private var refreshDisplaysAllSources = false
    @ObservationIgnored private var sourceRefreshTokens: [String: UUID] = [:]

    private struct LocalSnapshot: Sendable {
        var revision: UInt64 = 0
        var versions: [String: String?] = [:]
        var state: LiveParsePluginState?
    }

    // The lock owns only revision-tagged values. Disk reads run outside it.
    @ObservationIgnored private let localSnapshot = OSAllocatedUnfairLock(initialState: LocalSnapshot())

    /// 是否有插件正在安装
    public var isInstalling: Bool {
        remotePlugins.contains { $0.installState == .installing }
    }

    @ObservationIgnored
    private let sourceURLsKey = "AngelLive.PluginSource.URLs"

    @ObservationIgnored
    private let sourcePluginIdsKey = "AngelLive.PluginSource.PluginIds"

    @ObservationIgnored
    private let sourceRevisionKey = "AngelLive.PluginSource.SyncRevision"

    @ObservationIgnored
    private let updater: LiveParsePluginUpdater
    @ObservationIgnored private let pluginManager: LiveParsePluginManager
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let syncSourceChanges: Bool
    @ObservationIgnored private let isFullUIEnabled: @MainActor () -> Bool

    @ObservationIgnored private let indexFetchTimeout: Duration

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
        isFullUIEnabled: @escaping @MainActor () -> Bool = { PersistentSyncRetryCoordinator.shared.isFullUIEnabled }
    ) {
        self.pluginManager = pluginManager
        self.defaults = defaults
        self.syncSourceChanges = syncSourceChanges
        self.indexFetchTimeout = indexFetchTimeout
        self.isFullUIEnabled = isFullUIEnabled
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
        if PersistentSyncRetryCoordinator.shared.isFullUIEnabled {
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
            // ShellUI 保留既有一次性同步路径。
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

    private func saveSourcePluginIds() {
        let serialized = sourcePluginIds.mapValues { Array($0) }
        defaults.set(serialized, forKey: sourcePluginIdsKey)
    }

    @MainActor
    public func addSource(_ urlString: String) {
        persistSourceIfNeeded(urlString)
    }

    /// 读取某个订阅源的健康状态(未知时返回 .unknown)
    public func health(for urlString: String) -> PluginSourceHealth {
        sourceHealth[urlString.trimmingCharacters(in: .whitespacesAndNewlines)] ?? .unknown
    }

    /// 添加订阅源。返回已保存的地址，暂时无法获取索引的地址可由用户重试。
    @MainActor
    public func addSourceFromInput(_ input: String) async -> [String] {
        await addSourceFromInput(input, requireValidIndex: false)
    }

    /// 仅凭正文前缀推断的订阅必须先成功解析完整索引，不能把任意 JSON 保存为待重试的源。
    @MainActor
    func addSourceFromInput(_ input: String, requireValidIndex: Bool) async -> [String] {
        switch await validateAndLoadSource(
            input, allowDirectInput: true, detectPlaylist: false, requireValidIndex: requireValidIndex
        ) {
        case .sources(let urls): urls
        case .playlist: []
        }
    }

    /// 与 `addSourceFromInput` 相同，但地址内容是 m3u 播放列表时不当作插件源保存，
    /// 而是返回 `.playlist`，交由调用方走添加播放列表流程。
    @MainActor
    public func addSourceOrDetectPlaylist(_ input: String) async -> PluginSourceInputResult {
        await validateAndLoadSource(input, allowDirectInput: true, detectPlaylist: true)
    }

    /// 仅处理 key 形式的订阅源输入。
    /// 若输入不是 key，则返回空数组，交由调用方按普通视频链接处理。
    @MainActor
    public func addSourceWithKeyResolution(_ input: String) async -> [String] {
        switch await validateAndLoadSource(input, allowDirectInput: false, detectPlaylist: false) {
        case .sources(let urls): urls
        case .playlist: []
        }
    }

    /// 乐观添加订阅源:
    /// - key / 显式 .json 订阅一旦确定为订阅意图,就先把源持久化下来(即使当前拉取失败),
    ///   失败时把该源标记为 `.failed`,用户可在列表里重试或删除 —— 临时不可达的源也能先存上。
    /// - 当 `allowDirectInput == false` 且输入不是 key 时仍返回空,保留"普通视频链接走书签兜底"的判定。
    @MainActor
    private func validateAndLoadSource(
        _ input: String,
        allowDirectInput: Bool,
        detectPlaylist: Bool,
        requireValidIndex: Bool = false
    ) async -> PluginSourceInputResult {
        // Dismissing an input flow must not optimistically persist a cancelled request.
        var inputCancelled: Bool { Task.isCancelled }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !inputCancelled else { return .sources([]) }

        errorMessage = nil
        await PluginSourceKeyService.shared.fetchKeys()
        guard !inputCancelled else { return .sources([]) }

        let resolvedCandidates = await PluginSourceKeyService.shared.resolveKey(trimmed)
        guard !inputCancelled else { return .sources([]) }
        // 非 key 且不允许直接输入(用于区分订阅源 vs 视频书签):交回调用方按视频处理。
        if resolvedCandidates == nil, !allowDirectInput {
            return .sources([])
        }

        // key 解析出的多个候选是同一索引的镜像源,只持久化其中一个;直接输入则就是这一个 URL。
        let candidates = (resolvedCandidates ?? [trimmed]).filter { URL(string: $0) != nil }
        guard let primary = candidates.first else {
            errorMessage = invalidSourceURLDescription
            return .sources([])
        }

        isFetchingIndex = true
        defer { isFetchingIndex = false }

        // 依次尝试候选(镜像),第一个成功的成为持久化的源。
        // 添加订阅源本身不下载 JS、不触发安装,无需 consent;
        // 安装时结合索引与暂存的 manifest 确认登录要求。
        var lastError: Error?
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            do {
                let index = try await fetchIndexWithTimeout(url: url)
                guard !inputCancelled else { return .sources([]) }
                persistSourceIfNeeded(candidate)
                applyFetchedIndex(index, sourceURL: candidate)
                return .sources([candidate])
            } catch LiveParsePluginIndexFetchError.nonJSONResponse(let diagnostics)
                        where detectPlaylist && diagnostics.isPlaylist {
                guard !inputCancelled else { return .sources([]) }
                // m3u 播放列表不是插件源：不持久化、不标记异常。
                errorMessage = nil
                return .playlist(url: candidate)
            } catch {
                guard !inputCancelled else { return .sources([]) }
                lastError = error
                Logger.warning(
                    "Source validation failed for \(LiveParsePluginUpdater.redactedOrigin(for: url)): \(Self.friendlySourceErrorDescription(error))",
                    category: .plugin
                )
            }
        }

        // 所有候选都拉取失败:乐观地把主候选存下来并标记异常,源不丢,用户可重试/删除。
        guard !inputCancelled, !requireValidIndex else { return .sources([]) }
        persistSourceIfNeeded(primary)
        if let lastError {
            sourceHealth[primary] = .failed(sourceErrorDescription(lastError))
        } else {
            sourceHealth[primary] = .failed(
                PersistentSyncRetryCoordinator.shared.isFullUIEnabled
                    ? "暂时无法加载订阅源，请稍后重试或联系订阅源提供者。"
                    : "暂时无法拉取插件索引"
            )
        }
        return .sources([primary])
    }

    @MainActor
    private func persistSourceIfNeeded(_ urlString: String) {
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

    private func applyFetchedIndex(_ index: LiveParseRemotePluginIndex, sourceURL: String) {
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sourcePluginIds[trimmed] = Set(index.plugins.map(\.pluginId))
        updateSourceCatalog(index.plugins, sourceURL: trimmed)
        saveSourcePluginIds()
        sourceHealth[trimmed] = .healthy(pluginCount: index.plugins.count)
        displayedSources = [trimmed]
        publishCatalogs()
    }

    private func makeRemoteDisplayItem(from item: LiveParseRemotePluginItem, sourceURL: String) -> RemotePluginDisplayItem {
        let displayItem = RemotePluginDisplayItem(item: item, sourceURL: sourceURL, archive: .init())
        if installedVersion(for: item.pluginId) != nil {
            displayItem.installState = .installed
        }
        return displayItem
    }

    /// Refreshes one source's concrete catalog while retaining observable item
    /// identity for unchanged entries and install state for unchanged archives.
    private func updateSourceCatalog(
        _ items: [LiveParseRemotePluginItem],
        sourceURL: String
    ) {
        let existingItems = sourceRemotePlugins[sourceURL] ?? []
        sourceRemotePlugins[sourceURL] = items.map { item in
            if let existing = existingItems.first(where: {
                $0.id == item.pluginId && $0.item.version == item.version && $0.item.sha256 == item.sha256
            }) {
                return existing.item == item ? existing : RemotePluginDisplayItem(item: item, sourceURL: sourceURL, archive: existing.archive)
            }
            return makeRemoteDisplayItem(from: item, sourceURL: sourceURL)
        }
    }

    @MainActor
    public func removeSource(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        detachSource(trimmed)
        publishCatalogs()
    }

    @MainActor
    private func detachSource(_ trimmed: String) {
        sourceURLs.removeAll { $0 == trimmed }
        sourcePluginIds.removeValue(forKey: trimmed)
        sourceRemotePlugins.removeValue(forKey: trimmed)
        sourceHealth.removeValue(forKey: trimmed)
        sourceRefreshTokens.removeValue(forKey: trimmed)
        sourceRefreshURLs.remove(trimmed)
        displayedSources.removeAll { $0 == trimmed }
        saveSourceURLs()
        saveSourcePluginIds()
    }

    @MainActor
    public func removeSource(_ urlString: String, includesAssociatedPlugins: Bool) {
        guard includesAssociatedPlugins else {
            removeSource(urlString)
            return
        }
        guard let removed = detachAssociatedSource(urlString) else { return }
        let inventory = removalInventory()
        let ids = associatedPluginIDs(removed, inventory: inventory)
        let log = beginUninstall(ids)
        let result = Self.performUninstall(ids, manager: pluginManager, expected: inventory.state)
        finishUninstall(result, log: log)
    }

    private struct RemovedSource {
        let normalized: String
        let declared: Set<String>
        let hadCatalog: Bool
    }

    @MainActor
    private func detachAssociatedSource(_ urlString: String) -> RemovedSource? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sourceURLs.contains(trimmed) else { return nil }
        let removed = RemovedSource(normalized: LiveParsePluginStorage.normalizedSourceURL(trimmed),
                                    declared: sourcePluginIds[trimmed] ?? [], hadCatalog: hasCachedCatalog(for: trimmed))
        detachSource(trimmed)
        return removed
    }

    private struct RemovalInventory: Sendable {
        let ids: Set<String>
        let state: LiveParsePluginState
        let revision: UInt64
    }

    private func removalInventory() -> RemovalInventory {
        let revision = LiveParsePluginStorage.currentMutationRevision
        return RemovalInventory(ids: installedSandboxPluginIds(), state: storedPluginState(), revision: revision)
    }

    @concurrent
    private func removalInventoryAsync() async -> RemovalInventory { removalInventory() }

    @MainActor
    private func associatedPluginIDs(_ removed: RemovedSource, inventory: RemovalInventory) -> [String] {
        guard !sourceURLs.contains(where: { LiveParsePluginStorage.normalizedSourceURL($0) == removed.normalized }) else { return [] }
        let coverageKnown = sourceURLs.allSatisfy(hasCachedCatalog)
        let covered = Set(sourceURLs.flatMap { sourcePluginIds[$0] ?? [] })
        return inventory.ids.filter { pluginId in
            guard !covered.contains(pluginId) else { return false }
            if let owner = inventory.state.plugins[pluginId]?.sourceURL {
                return LiveParsePluginStorage.normalizedSourceURL(owner) == removed.normalized
            }
            return coverageKnown && (removed.declared.contains(pluginId) || !removed.hadCatalog)
        }.sorted()
    }

    /// 删除订阅源并移除该源对应的已安装插件。
    ///
    /// 删除永远即时:先同步把 URL 从列表里摘掉(UI 立刻更新),再用本地缓存 + 孤儿兜底
    /// 决定卸载哪些插件 —— 全程不发任何网络请求。这样失效/不可达的源也能秒删,
    /// 不会再被 30s 的索引拉取超时卡住(这正是之前"删不掉"的根因)。
    @MainActor
    public func removeSourceAndAssociatedPlugins(_ urlString: String) async {
        guard let removed = detachAssociatedSource(urlString) else { return }
        activeUninstalls += 1
        defer { activeUninstalls -= 1 }
        var inventory: RemovalInventory
        repeat {
            inventory = await removalInventoryAsync()
        } while inventory.revision != LiveParsePluginStorage.currentMutationRevision
        let ids = associatedPluginIDs(removed, inventory: inventory)
        _ = await uninstallAsync(ids, expected: inventory.state)
    }

    private func hasCachedCatalog(for source: String) -> Bool {
        sourceRemotePlugins[source] != nil || sourcePluginIds[source]?.isEmpty == false
    }

    /// 列出 Application Support/LiveParse/plugins/ 下的实际安装目录。
    /// builtIn(随 bundle 分发)不在这里,所以这个集合天然只包含沙盒安装的插件。
    private func installedSandboxPluginIds() -> Set<String> {
        let root = pluginManager.storage.pluginsRootDirectory
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return Set(
            urls
                .filter { $0.hasDirectoryPath }
                .map { $0.lastPathComponent }
                .filter { !$0.isEmpty }
        )
    }

    // MARK: - 拉取远程索引

    @MainActor
    public func fetchIndex(from urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            errorMessage = invalidSourceURLDescription
            return
        }

        isFetchingIndex = true
        errorMessage = nil
        defer { isFetchingIndex = false }

        do {
            let index = try await fetchIndexWithTimeout(url: url)
            applyFetchedIndex(index, sourceURL: trimmed)
        } catch {
            errorMessage = PersistentSyncRetryCoordinator.shared.isFullUIEnabled
                ? sourceErrorDescription(error)
                : "拉取插件索引失败: \(Self.detailedErrorDescription(error))"
        }
    }

    /// 从所有订阅源检查可更新版本
    @MainActor
    public func refreshAvailableUpdates() async {
        await refreshSourceIndexes(displaysAllSources: false)
    }

    @MainActor
    private var healthySourceURLs: [String] {
        sourceURLs.filter { if case .healthy = sourceHealth[$0] { true } else { false } }
    }

    /// After adding a source, management can restore the ordered union of healthy
    /// snapshots without fetching every index a second time.
    @MainActor
    public func refreshCatalogFromLoadedSources(displaysAllSources: Bool = false) async {
        if displaysAllSources {
            displayedSources = healthySourceURLs
            publishCatalogs()
            return
        }
        if sourceRemotePlugins.isEmpty && !sourceURLs.isEmpty {
            await refreshAvailableUpdates()
        } else {
            publishCatalogs()
        }
    }

    /// 从所有已添加的订阅源拉取索引并合并到 remotePlugins（不覆盖，按 pluginId 去重）
    @MainActor
    public func fetchAllSourceIndexes() async {
        await refreshSourceIndexes(displaysAllSources: true)
    }

    @MainActor
    private func refreshSourceIndexes(displaysAllSources: Bool) async {
        if displaysAllSources {
            refreshDisplaysAllSources = true
            isFetchingIndex = true
        } else {
            isCheckingUpdates = true
        }
        if let sourceRefreshTask {
            // A request started before a source was added cannot cover the new URL.
            let needsFollowUp = !Set(sourceURLs).isSubset(of: sourceRefreshURLs)
            await sourceRefreshTask.value
            if needsFollowUp && !Task.isCancelled {
                await refreshSourceIndexes(displaysAllSources: displaysAllSources)
            }
            return
        }
        errorMessage = nil
        let sources = sourceURLs
        sourceRefreshURLs = Set(sources)
        let task = Task {
            defer {
                refreshDisplaysAllSources = false
                sourceRefreshTask = nil
                sourceRefreshURLs.removeAll()
                isFetchingIndex = false
                isCheckingUpdates = false
            }
            await fetchSourceIndexSnapshots(sources)
        }
        sourceRefreshTask = task
        await task.value
    }

    @MainActor
    private func fetchSourceIndexSnapshots(_ sources: [String]) async {
        let token = UUID()
        var requests: [(source: String, url: URL)] = []
        for source in sources where sourceRefreshURLs.contains(source) && sourceRefreshTokens[source] != token {
            sourceRefreshTokens[source] = token
            guard let url = URL(string: source) else {
                sourceHealth[source] = .failed(invalidSourceURLDescription)
                continue
            }
            if refreshDisplaysAllSources { sourceHealth[source] = .checking }
            requests.append((source, url))
        }
        // Keep each key in the owner that publishes the catalog. Swift 6.4 release
        // builds lost it when a throwing child returned both the key and its result.
        let pending = requests.map { request in
            (source: request.source, fetch: Task { try await fetchIndexWithTimeout(url: request.url) })
        }
        let results = await withTaskCancellationHandler {
            var results: [String: Result<LiveParseRemotePluginIndex, Error>] = [:]
            for request in pending {
                results[request.source] = await request.fetch.result
            }
            return results
        } onCancel: {
            for request in pending { request.fetch.cancel() }
        }
        let subscribed = Set(sourceURLs)
        sourcePluginIds = sourcePluginIds.filter { subscribed.contains($0.key) }
        for source in sources where sourceRefreshTokens[source] == token {
            sourceRefreshTokens.removeValue(forKey: source)
            switch results[source] {
            case .success(let index):
                sourcePluginIds[source] = Set(index.plugins.map(\.pluginId))
                updateSourceCatalog(index.plugins, sourceURL: source)
                sourceHealth[source] = .healthy(pluginCount: index.plugins.count)
            case .failure(let error):
                sourceHealth[source] = .failed(sourceErrorDescription(error))
            case nil:
                break
            }
        }
        if sourceURLs.isEmpty && !refreshDisplaysAllSources {
            sourceRemotePlugins = [:]
            sourceHealth = [:]
            displayedSources = []
        } else if refreshDisplaysAllSources {
            displayedSources = healthySourceURLs
        }
        saveSourcePluginIds()
        publishCatalogs()
    }

    /// 重新拉取单个订阅源(列表行"重试"用)。
    /// 成功后替换该源快照，重算展示目录及可更新版本；
    /// 失败只更新该源 health,不影响其它源已加载的内容。
    @MainActor
    @discardableResult
    public func refreshSource(_ urlString: String) async -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sourceURLs.contains(trimmed) else { return false }
        guard let url = URL(string: trimmed) else {
            sourceHealth[trimmed] = .failed(invalidSourceURLDescription)
            return false
        }

        sourceHealth[trimmed] = .checking
        let token = UUID()
        sourceRefreshTokens[trimmed] = token
        defer {
            if sourceRefreshTokens[trimmed] == token { sourceRefreshTokens.removeValue(forKey: trimmed) }
        }
        do {
            let index = try await fetchIndexWithTimeout(url: url)
            guard sourceRefreshTokens[trimmed] == token else { return false }
            sourcePluginIds[trimmed] = Set(index.plugins.map(\.pluginId))
            updateSourceCatalog(index.plugins, sourceURL: trimmed)
            saveSourcePluginIds()
            sourceHealth[trimmed] = .healthy(pluginCount: index.plugins.count)
            if !displayedSources.contains(trimmed) { displayedSources.append(trimmed) }
            publishCatalogs()
            return true
        } catch {
            guard sourceRefreshTokens[trimmed] == token else { return false }
            sourceHealth[trimmed] = .failed(sourceErrorDescription(error))
            publishCatalogs()
            return false
        }
    }

    /// Returns the concrete catalog for an explicit set of sources. Passing
    /// `nil` retains the legacy all-source catalog. Explicit source scopes only
    /// use their own latest successful, currently healthy indexes.
    @MainActor
    public func catalogPlugins(forSourceURLs sourceURLs: [String]?) -> [RemotePluginDisplayItem] {
        Self.resolveCatalogPlugins(
            sourceURLs: sourceURLs,
            allPlugins: remotePlugins,
            sourceHealth: sourceHealth,
            sourceRemotePlugins: sourceRemotePlugins
        )
    }

    static func resolveCatalogPlugins(
        sourceURLs: [String]?,
        allPlugins: [RemotePluginDisplayItem],
        sourceHealth: [String: PluginSourceHealth],
        sourceRemotePlugins: [String: [RemotePluginDisplayItem]]
    ) -> [RemotePluginDisplayItem] {
        guard let sourceURLs else { return allPlugins }

        var seenPluginIds = Set<String>()
        var result: [RemotePluginDisplayItem] = []
        for sourceURL in sourceURLs {
            let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let health = sourceHealth[trimmed], case .healthy = health else { continue }
            for item in sourceRemotePlugins[trimmed] ?? [] where seenPluginIds.insert(item.id).inserted {
                result.append(item)
            }
        }
        return result
    }

    @MainActor
    public func installPlugin(_ displayItem: RemotePluginDisplayItem) async -> Bool {
        guard !isManagementBusy, installedVersion(for: displayItem.id) == nil else { return false }
        let candidate: RemotePluginDisplayItem
        if displayItem.sourceURL == nil, let owner = uniqueSubscribedOwner(for: displayItem.id),
           sourceURLs.contains(where: { source in
               guard LiveParsePluginStorage.isSamePublisher(source, owner),
                     case .healthy = sourceHealth[source] else { return false }
               return sourceRemotePlugins[source]?.contains { $0.item == displayItem.item } == true
           }) {
            let matchingSource = sourceURLs.first { source in
                guard LiveParsePluginStorage.isSamePublisher(source, owner),
                      case .healthy = sourceHealth[source] else { return false }
                return sourceRemotePlugins[source]?.contains { $0.item == displayItem.item } == true
            } ?? owner
            candidate = RemotePluginDisplayItem(item: displayItem.item, sourceURL: matchingSource, archive: displayItem.archive)
        } else {
            candidate = displayItem
        }
        defer { publishCatalogs() }
        return await Self.runInstallBatch(
            installBatch, candidates: [candidate], updater: updater, pluginManager: pluginManager,
            consentRequester: consentRequester, individualInstall: true,
            streamsInstalls: true, progress: installationProgressStore
        ) == 1
    }

    /// Installs an explicit set of currently uninstalled catalog entries.
    /// The input order is retained after de-duplication; catalog entries not in
    /// the requested scope, already-installed entries, and in-flight entries
    /// are excluded before the first suspension.
    /// Individual confirmation asks as each login plugin is reached and skips only declined entries.
    @MainActor
    @discardableResult
    public func installPlugins(
        pluginIds: [String],
        sourceURLs: [String]? = nil,
        confirmLoginIndividually: Bool = false
    ) async -> Int {
        guard !isManagementBusy else { return 0 }

        let candidates = Self.installCandidates(
            pluginIds: pluginIds,
            remotePlugins: catalogPlugins(forSourceURLs: sourceURLs),
            isInstalled: { [self] pluginId in installedVersion(for: pluginId) != nil }
        )
        guard !candidates.isEmpty else { return 0 }

        defer { publishCatalogs() }
        return await Self.runInstallBatch(
            installBatch, candidates: candidates, updater: updater,
            pluginManager: pluginManager, consentRequester: consentRequester,
            consentDenialPolicy: confirmLoginIndividually ? .confirmIndividually : .cancelBatch,
            individualInstall: confirmLoginIndividually,
            streamsInstalls: true, progress: installationProgressStore
        )
    }

    @MainActor
    static func runInstallBatch(
        _ batch: PluginInstallBatch,
        candidates: [RemotePluginDisplayItem],
        updater: LiveParsePluginUpdater,
        pluginManager: LiveParsePluginManager,
        consentRequester: (any PluginInstallConsentRequesting)?,
        consentDenialPolicy: PluginInstallBatch.ConsentDenialPolicy = .cancelBatch,
        individualInstall: Bool = false,
        streamsInstalls: Bool = true,
        progress: PluginInstallationProgressStore = PluginInstallationProgressStore(),
        stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    ) async -> Int {
        guard !batch.isRunning else { return 0 }
        let candidatesById = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let displayNames = candidatesById.mapValues(\.displayName)
        var staged: [String: (manifest: LiveParsePluginManifest, directory: URL)] = [:]
        defer {
            for id in candidatesById.keys { progress.clear(for: id) }
            for id in candidatesById.keys where batch.outcomes[id] == .cancelled {
                candidatesById[id]?.installState = .notInstalled
            }
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        func outcome(for error: Error, item: RemotePluginDisplayItem) -> PluginInstallBatch.Outcome {
            if Task.isCancelled || error is CancellationError {
                item.installState = .notInstalled
                return .cancelled
            }
            let message = Self.detailedErrorDescription(error)
            Logger.error(error, message: "安装插件失败: \(item.id)@\(item.item.version)", category: .general)
            item.installState = .failed(message)
            return .failed(message)
        }

        return await batch.run(
            streamsInstalls: streamsInstalls,
            pluginIds: candidates.map(\.id),
            displayNames: displayNames,
            knownLoginPluginIds: Set(candidatesById.values.filter(\.requiresLogin).map(\.id)),
            consentDenialPolicy: consentDenialPolicy,
            requestLoginConsent: { ids in
                guard let consentRequester else { return false }
                let plugins = ids.map { LoginPluginEntry(pluginId: $0, displayName: displayNames[$0] ?? $0) }
                if individualInstall, let first = plugins.first {
                    return await consentRequester.requestConsent(
                        reason: .installingLoginPlugin(pluginId: first.pluginId, displayName: first.displayName)
                    )
                }
                return await consentRequester.requestConsent(
                    reason: .installingLoginPluginsBatch(plugins: plugins)
                )
            },
            prepare: { id in
                guard let displayItem = candidatesById[id] else {
                    return .finished(.failed("插件已移除，请重新加载订阅源。"))
                }
                displayItem.installState = .installing
                do {
                    let directory = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    let manifest = try await updater.install(item: displayItem.item, stagingDirectory: directory) {
                        progress.report($0, for: id)
                    }
                    try Task.checkCancellation()
                    displayItem.archive.manifestRequiresLogin = manifest.requiresLogin
                    staged[id] = (manifest, directory)
                    if !streamsInstalls { progress.clear(for: id) }
                    return .ready(requiresLogin: manifest.requiresLogin)
                } catch {
                    return .finished(outcome(for: error, item: displayItem))
                }
            },
            didFinishPlugin: { id in
                // A staged plugin may be declined while later entries are still waiting for permission.
                if consentDenialPolicy == .confirmIndividually, batch.outcomes[id] == .cancelled {
                    candidatesById[id]?.installState = .notInstalled
                }
                progress.clear(for: id)
            },
            install: { id in
                guard let entry = staged[id], let item = candidatesById[id] else {
                    return .failed("插件已移除，请重新加载订阅源。")
                }
                do {
                    try await updater.activateStaged(
                        manifest: entry.manifest, directory: entry.directory, manager: pluginManager,
                        sourceURL: item.sourceURL,
                        progress: { progress.report($0, for: id) }
                    )
                    item.installState = .installed
                    return .installed
                } catch {
                    return outcome(for: error, item: item)
                }
            }
        )
    }

    static func installCandidates(
        pluginIds: [String],
        remotePlugins: [RemotePluginDisplayItem],
        isInstalled: (String) -> Bool
    ) -> [RemotePluginDisplayItem] {
        var firstItemById: [String: RemotePluginDisplayItem] = [:]
        for item in remotePlugins where firstItemById[item.id] == nil {
            firstItemById[item.id] = item
        }

        var seen = Set<String>()
        return pluginIds.compactMap { pluginId in
            guard seen.insert(pluginId).inserted,
                  let item = firstItemById[pluginId],
                  !isInstalled(pluginId) else { return nil }
            switch item.installState {
            case .notInstalled, .failed:
                return item
            case .installing, .installed:
                return nil
            }
        }
    }

    /// A declined login prompt still allows installation of plugins that require no login.
    @MainActor
    public func installAll() async -> Int {
        await installAll(consentRequester: consentRequester, consentDenialPolicy: .skipLoginPlugins, streamsInstalls: false)
    }

    /// Shared automatic installs use the host mode in effect when the batch starts.
    @MainActor
    public func installAll(consentRequester: (any PluginInstallConsentRequesting)?) async -> Int {
        let fullUI = isFullUIEnabled()
        return await installAll(
            consentRequester: consentRequester ?? self.consentRequester,
            consentDenialPolicy: fullUI ? .cancelBatch : .skipLoginPlugins,
            streamsInstalls: fullUI
        )
    }

    @MainActor
    private func installAll(
        consentRequester: (any PluginInstallConsentRequesting)?,
        consentDenialPolicy: PluginInstallBatch.ConsentDenialPolicy,
        streamsInstalls: Bool
    ) async -> Int {
        guard !isManagementBusy else { return 0 }
        let candidates = remotePlugins.filter { catalogActionState(for: $0) == .install }
        guard !candidates.isEmpty else { return 0 }
        installTotalCount = candidates.count
        defer {
            installTotalCount = 0
            publishCatalogs()
        }
        return await Self.runInstallBatch(
            installBatch, candidates: candidates, updater: updater, pluginManager: pluginManager,
            consentRequester: consentRequester, consentDenialPolicy: consentDenialPolicy,
            streamsInstalls: streamsInstalls, progress: installationProgressStore
        )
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

    private func storedPluginState() -> LiveParsePluginState {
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

    public func hasUpdate(for pluginId: String) -> Bool {
        guard let installedVersion = installedVersion(for: pluginId),
              let remoteVersion = latestRemoteItemsByPluginId[pluginId]?.version else {
            return false
        }
        return semverCompare(remoteVersion, installedVersion) > 0
    }

    /// Cached declarations still identify a publisher when its latest refresh failed.
    @MainActor
    private func uniqueSubscribedOwner(for pluginId: String) -> String? {
        let sources = sourceURLs.filter { sourcePluginIds[$0]?.contains(pluginId) == true }
        let publishers = Set(sources.map(LiveParsePluginStorage.publisherIdentity))
        guard publishers.count == 1, let first = sources.first else { return nil }
        return LiveParsePluginStorage.normalizedSourceURL(first)
    }

    /// Agreement on the current archive grants no authority over a later release.
    @MainActor
    private func catalogsAgree(on item: LiveParseRemotePluginItem) -> Bool {
        let digest = item.sha256
        guard digest.utf8.count == 64, digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
        let expected = digest.lowercased()
        let sources = sourceURLs.filter { sourcePluginIds[$0]?.contains(item.pluginId) == true }
        guard !sources.isEmpty else { return false }
        return sources.allSatisfy { source in
            guard case .healthy = sourceHealth[source], let entries = sourceRemotePlugins[source] else { return false }
            var foundVersion = false
            for entry in entries where entry.id == item.pluginId {
                if semverCompare(entry.item.version, item.version) < 0 { continue }
                guard entry.item.version == item.version, entry.item.sha256.lowercased() == expected else {
                    return false
                }
                foundVersion = true
            }
            return foundVersion
        }
    }

    @MainActor
    private func previouslyAuthorizedLoginManifest(
        pluginId: String, approval: LiveParsePluginState.PluginRecord?
    ) -> LiveParsePluginManifest? {
        guard approval?.approvedLoginRequired != false,
              let manifest = try? pluginManager.manifestForUpdate(pluginId: pluginId, record: approval),
              manifest.requiresLogin else { return nil }
        return manifest
    }

    /// Preflight for automatic updates. The verified archive still passes
    /// through approveUpdate before activation.
    @MainActor
    public func canAttemptSilentUpdate(for pluginId: String) -> Bool {
        guard hasUpdate(for: pluginId),
              let candidate = latestCandidates[pluginId],
              let source = candidate.sourceURL, sourceURLs.contains(source),
              case .healthy = sourceHealth[source] else { return false }

        let approval = storedPluginState().plugins[pluginId]
        guard automaticAuthorization(for: candidate.item, source: source, owner: approval?.sourceURL) != nil else {
            return false
        }
        if candidate.item.requiresLogin {
            return previouslyAuthorizedLoginManifest(pluginId: pluginId, approval: approval) != nil
        }
        return true
    }

    public func latestVersion(for pluginId: String) -> String? {
        latestRemoteItemsByPluginId[pluginId]?.version
    }

    public func latestDisplayItem(for pluginId: String) -> RemotePluginDisplayItem? {
        latestCandidates[pluginId]
    }

    public func latestSourceURL(for pluginId: String) -> String? {
        latestCandidates[pluginId]?.sourceURL
    }

    /// Returns true once at least one plugin is installed, at least one active source
    /// exists in scope, and every active source in scope has completed verification
    /// with a `.healthy` snapshot. Locally installed plugins not present in current
    /// subscribed catalogs do not keep the management summary stuck in `.unchecked`.
    public func isVerifiedCurrent(
        installedPluginIds: [String],
        scopeSourceURLs: [String]? = nil
    ) -> Bool {
        let activeSources = scopeSourceURLs ?? sourceURLs
        guard !installedPluginIds.isEmpty, !activeSources.isEmpty else { return false }
        return activeSources.allSatisfy {
            if case .healthy = health(for: $0) { return true }
            return false
        }
    }

    public func catalogActionState(for displayItem: RemotePluginDisplayItem) -> RemotePluginCatalogActionState {
        RemotePluginCatalogActionState.resolve(
            installState: displayItem.installState,
            isInstalled: installedVersion(for: displayItem.id) != nil,
            hasUpdate: hasUpdate(for: displayItem.id),
            isUpdating: updatingPluginIds.contains(displayItem.id)
        )
    }

    @MainActor
    @discardableResult
    public func updatePlugin(pluginId: String, allowInteractiveConsent: Bool = true) async -> Bool {
        guard let candidate = latestCandidates[pluginId], hasUpdate(for: pluginId),
              !updatingPluginIds.contains(pluginId) else { return false }

        errorMessage = nil
        updatingPluginIds.insert(pluginId)
        defer { updatingPluginIds.remove(pluginId) }

        do {
            try await installUpdate(candidate, allowInteractiveConsent: allowInteractiveConsent)
            return true
        } catch PluginInstallConsentError.userDeclined {
            return false
        } catch {
            errorMessage = "更新插件失败: \(error.localizedDescription)"
            return false
        }
    }

    /// Updates an explicit set of installed plugins without installing catalog
    /// entries. Snapshot versions before suspension and reuse the updater's
    /// activation, last-good, pinned-version retention and rollback behavior.
    @MainActor
    @discardableResult
    public func updateAllPlugins(pluginIds: [String], allowInteractiveConsent: Bool = true) async -> Int {
        guard !updateBatch.isRunning, !installBatch.isRunning, !isInstalling,
              installTotalCount == 0, updatingPluginIds.isEmpty,
              !isFetchingIndex, !isCheckingUpdates else { return 0 }
        let candidates = pluginIds.filter {
            allowInteractiveConsent ? hasUpdate(for: $0) : canAttemptSilentUpdate(for: $0)
        }
        guard !candidates.isEmpty else { return 0 }
        errorMessage = nil
        let items = latestCandidates
        // Reserve the whole queue before the first suspension. Existing
        // automatic/single-update entry points already honor this set.
        let reservedIds = Set(candidates)
        let progress = allowInteractiveConsent ? installationProgressStore : nil
        updatingPluginIds.formUnion(reservedIds)
        defer {
            if let progress {
                for id in reservedIds { progress.clear(for: id) }
            }
            publishCatalogs()
            updatingPluginIds.subtract(reservedIds)
        }
        return await updateBatch.run(
            pluginIds: candidates,
            yieldBetweenUpdates: !allowInteractiveConsent,
            didFinishPlugin: { id in progress?.clear(for: id) }
        ) { [self] id in
            guard let item = items[id], installedVersion(for: id) != nil else {
                return .failed("插件已移除，请重新检查更新。")
            }
            let report: PluginInstallationProgressHandler?
            if let progress {
                report = { progress.report($0, for: id) }
            } else {
                report = nil
            }
            do {
                try await installUpdate(
                    item, allowInteractiveConsent: allowInteractiveConsent,
                    publishesCatalogImmediately: false, progress: report
                )
                return .updated
            } catch PluginInstallConsentError.userDeclined {
                updateBatch.cancel(id)
                return .cancelled
            } catch {
                if Task.isCancelled || error is CancellationError { return .cancelled }
                return .failed(Self.detailedErrorDescription(error))
            }
        }
    }

    @MainActor
    private func installUpdate(
        _ candidate: RemotePluginDisplayItem,
        allowInteractiveConsent: Bool,
        publishesCatalogImmediately: Bool = true,
        progress: PluginInstallationProgressHandler? = nil
    ) async throws {
        guard let source = candidate.sourceURL else { throw PluginInstallConsentError.userDeclined }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = try await updater.install(item: candidate.item, stagingDirectory: directory, progress: progress)
        guard let decision = updateAuthorization(manifest, candidate: candidate, source: source) else {
            throw PluginInstallConsentError.userDeclined
        }
        try await updater.activateStaged(
            manifest: manifest, directory: directory, manager: pluginManager,
            sourceURL: decision.bindsPublisher ? source : nil, replacingExisting: true, progress: progress
        ) { [self] staged in
            await approveUpdate(decision, manifest: staged, candidate: candidate, source: source,
                                allowInteractiveConsent: allowInteractiveConsent)
        }
        _ = installedVersion(for: candidate.id)
        candidate.installState = .installed
        remotePlugins.first(where: { $0.id == candidate.id })?.installState = .installed
        if publishesCatalogImmediately { publishCatalogs() }
    }

    private enum UpdateAuthorization: Equatable {
        case publisher, archiveOnly
        case confirm(PluginInstallConsentReason, bindsPublisher: Bool)

        var bindsPublisher: Bool {
            switch self {
            case .publisher: true
            case .archiveOnly: false
            case .confirm(_, let bindsPublisher): bindsPublisher
            }
        }
    }

    @MainActor
    private func automaticAuthorization(
        for item: LiveParseRemotePluginItem, source: String, owner: String?
    ) -> UpdateAuthorization? {
        if let owner = owner ?? uniqueSubscribedOwner(for: item.pluginId) {
            return LiveParsePluginStorage.isSamePublisher(owner, source) ? .publisher : nil
        }
        return catalogsAgree(on: item) ? .archiveOnly : nil
    }

    @MainActor
    private func updateAuthorization(
        _ manifest: LiveParsePluginManifest, candidate: RemotePluginDisplayItem,
        source: String
    ) -> UpdateAuthorization? {
        guard let current = latestCandidates[candidate.id], current.sourceURL == source,
              current.item == candidate.item, sourceURLs.contains(source),
              case .healthy = sourceHealth[source], hasUpdate(for: candidate.id) else { return nil }
        let approval = storedPluginState().plugins[candidate.id]
        let owner = approval?.sourceURL
        let samePublisher = owner.map { LiveParsePluginStorage.isSamePublisher($0, source) } ?? false
        if let owner, !samePublisher,
           sourceURLs.contains(where: { LiveParsePluginStorage.isSamePublisher($0, owner) }) {
            return nil
        }
        guard let automatic = automaticAuthorization(for: candidate.item, source: source, owner: owner) else {
            return .confirm(.addingSubscriptionSource(url: source), bindsPublisher: true)
        }
        if manifest.requiresLogin {
            if let active = previouslyAuthorizedLoginManifest(pluginId: candidate.id, approval: approval) {
                let activeDomains = active.hostManagedCredentialDomains
                let approvedDomains = approval?.approvedCredentialDomains ?? activeDomains
                if manifest.hostManagedCredentialDomains.allSatisfy({
                    ManifestLoginFlow.matchesWebDomain($0, allowedDomains: activeDomains)
                        && ManifestLoginFlow.matchesWebDomain($0, allowedDomains: approvedDomains)
                }) { return automatic }
            }
            return .confirm(.installingLoginPlugin(pluginId: candidate.id, displayName: candidate.displayName),
                            bindsPublisher: automatic.bindsPublisher)
        }
        return automatic
    }

    @MainActor
    private func approveUpdate(
        _ decision: UpdateAuthorization, manifest: LiveParsePluginManifest,
        candidate: RemotePluginDisplayItem, source: String, allowInteractiveConsent: Bool
    ) async -> Bool {
        guard updateAuthorization(manifest, candidate: candidate, source: source) == decision else { return false }
        guard case .confirm(let reason, _) = decision else { return true }
        guard allowInteractiveConsent, let consentRequester else { return false }
        let approved = await consentRequester.requestConsent(reason: reason)
        return approved && updateAuthorization(manifest, candidate: candidate, source: source) == decision
    }

    private func publishCatalogs(state: LiveParsePluginState? = nil) {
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

    @MainActor
    @discardableResult
    public func uninstallPlugin(pluginId: String) -> Bool {
        let ids = [pluginId]
        let log = beginUninstall(ids)
        let result = Self.performUninstall(ids, manager: pluginManager, expected: nil)
        finishUninstall(result, log: log)
        return result.removed.contains(pluginId)
    }

    @MainActor
    @discardableResult
    public func uninstallPluginAsync(pluginId: String) async -> Bool {
        await uninstallPluginsAsync(pluginIds: [pluginId]).contains(pluginId)
    }

    /// Returns only IDs whose persistent record was removed. Reload once for the batch.
    @MainActor
    @discardableResult
    public func uninstallPluginsAsync(pluginIds: [String]) async -> Set<String> {
        guard !pluginIds.isEmpty else { return [] }
        activeUninstalls += 1
        defer { activeUninstalls -= 1 }
        var seen = Set<String>()
        return await uninstallAsync(pluginIds.filter { seen.insert($0).inserted }, expected: nil)
    }

    @MainActor
    private func uninstallAsync(_ ids: [String], expected: LiveParsePluginState?) async -> Set<String> {
        let log = beginUninstall(ids)
        let result = await Self.performUninstallAsync(ids, manager: pluginManager, expected: expected)
        var inventory: RemovalInventory
        repeat {
            inventory = await remainingInstallations(after: result.removed)
        } while inventory.revision != LiveParsePluginStorage.currentMutationRevision
        finishUninstall(result, log: log, inventory: inventory)
        return result.removed
    }

    // Only immutable manager/storage and the revision-protected snapshot are used
    // by these background reads. Observable catalogs stay on the main actor.
    @concurrent
    private func remainingInstallations(after ids: Set<String>) async -> RemovalInventory {
        let revision = LiveParsePluginStorage.currentMutationRevision
        let remaining = ids.filter { installedVersion(for: $0) != nil }
        return RemovalInventory(ids: remaining, state: storedPluginState(), revision: revision)
    }

    private struct UninstallResult: Sendable {
        var removed: Set<String> = []
        var failed: [String: String] = [:]
        var fileWarnings: Set<String> = []
        var reloadError: String?
    }

    @concurrent
    private static func performUninstallAsync(
        _ ids: [String], manager: LiveParsePluginManager, expected: LiveParsePluginState?
    ) async -> UninstallResult {
        performUninstall(ids, manager: manager, expected: expected)
    }

    private static func performUninstall(
        _ ids: [String], manager: LiveParsePluginManager, expected: LiveParsePluginState?
    ) -> UninstallResult {
        let storage = manager.storage
        var result = UninstallResult()
        var reservations: [(id: String, directory: URL, key: String)] = []
        defer { reservations.forEach { LiveParsePluginInstaller.release($0.key) } }
        for id in ids {
            guard let directory = try? storage.validatedPluginDirectory(pluginId: id) else {
                result.failed[id] = "插件目录无效。"
                continue
            }
            do {
                let key = try LiveParsePluginInstaller.reserve(pluginId: id, storage: storage)
                reservations.append((id, directory, key))
            } catch {
                result.failed[id] = "插件正在安装或更新，请稍后重试。"
            }
        }

        // A source removal must not uninstall a plugin that changed owners
        // between enumeration and acquiring its installation reservation.
        let current = expected == nil ? nil : storage.loadState()
        for (id, directory, _) in reservations {
            guard expected?.plugins[id] == current?.plugins[id] else {
                result.failed[id] = "插件状态已改变，请重新检查后再卸载。"
                continue
            }
            manager.evict(pluginId: id)
            do {
                try storage.removePluginRecord(pluginId: id)
            } catch {
                result.failed[id] = "删除插件状态失败，请稍后重试。"
                Logger.warning("Failed to update plugin state for uninstall", category: .plugin)
                continue
            }
            result.removed.insert(id)
            do {
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                    LiveParsePluginStorage.bumpMutationRevision()
                }
            } catch {
                // The persistent removal already committed. Preserve that result.
                result.fileWarnings.insert(id)
                Logger.warning("Failed to delete all uninstalled plugin files", category: .plugin)
            }
        }
        if !result.removed.isEmpty {
            do { try manager.reload() }
            catch { result.reloadError = "刷新插件失败: \(error.localizedDescription)" }
            PlatformCapability.invalidateCache()
        }
        return result
    }

    private struct UninstallLog {
        let start: Date
        let ids: [String]
        var entries: [String: UUID] = [:]
    }

    @MainActor
    private func beginUninstall(_ ids: [String]) -> UninstallLog {
        var log = UninstallLog(start: Date(), ids: ids)
        let console = PluginConsoleService.shared
        guard console.isEnabled else { return log }
        for id in ids where (try? LiveParsePluginStorage.validatePathComponent(id)) != nil {
            let entryID = console.log(tag: "Plugin", method: "uninstall", status: .loading)
            console.updateRequest(id: entryID, body: "pluginId: \(id)")
            log.entries[id] = entryID
        }
        return log
    }

    @MainActor
    private func finishUninstall(_ result: UninstallResult, log: UninstallLog, inventory: RemovalInventory? = nil) {
        for id in log.ids {
            if let failure = result.failed[id] { errorMessage = failure }
            guard let entryID = log.entries[id] else { continue }
            let response = result.fileWarnings.contains(id)
                ? "状态文件已更新，文件未能完全删除。" : "状态文件已更新，文件已删除。"
            PluginConsoleService.shared.updateStatus(
                id: entryID, status: result.removed.contains(id) ? .success : .error,
                duration: Date().timeIntervalSince(log.start),
                responseBody: result.removed.contains(id) ? response : nil,
                errorMessage: result.failed[id]
            )
        }
        if let failure = result.reloadError { errorMessage = failure }
        for item in sourceRemotePlugins.values.joined() where result.removed.contains(item.id) {
            let installed = inventory?.ids.contains(item.id) ?? (installedVersion(for: item.id) != nil)
            if result.fileWarnings.contains(item.id) || !installed {
                item.installState = .notInstalled
            }
        }
        publishCatalogs(state: inventory?.state)
    }

    // MARK: - Error Description Helper

    @MainActor
    private var invalidSourceURLDescription: String {
        isFullUIEnabled()
            ? Self.friendlySourceErrorDescription(URLError(.badURL))
            : "无效的 URL"
    }

    @MainActor
    func sourceErrorDescription(_ error: Error) -> String {
        isFullUIEnabled()
            ? Self.friendlySourceErrorDescription(error)
            : Self.detailedErrorDescription(error)
    }

    /// 面向订阅源用户的提示，仅使用错误类型和 HTTP 状态，不展示地址或响应内容。
    static func friendlySourceErrorDescription(_ error: Error) -> String {
        if let statusCode = (error as NSError).userInfo[LiveParsePluginUpdater.httpStatusCodeUserInfoKey] as? Int {
            switch statusCode {
            case 401, 403:
                return "订阅源拒绝访问（HTTP \(statusCode)），请联系订阅源提供者确认访问权限。"
            case 404, 410:
                return "订阅源地址不可用（HTTP \(statusCode)），请检查地址或联系订阅源提供者。"
            case 408, 504:
                return "订阅源响应超时（HTTP \(statusCode)），请稍后重试。"
            case 429:
                return "订阅源请求过于频繁（HTTP \(statusCode)），请稍后重试。"
            case 500...599:
                return "订阅源服务暂时不可用（HTTP \(statusCode)），请稍后重试。"
            default:
                return "订阅源请求失败（HTTP \(statusCode)），请稍后重试或联系订阅源提供者。"
            }
        }

        if let fetchError = error as? LiveParsePluginIndexFetchError {
            switch fetchError {
            case .nonJSONResponse:
                return "订阅源返回的内容不是有效的订阅数据，请检查地址或联系订阅源提供者。"
            case .decodingFailed:
                return "订阅源内容格式不正确，请联系订阅源提供者更新内容。"
            }
        }

        if error is DecodingError {
            return "订阅源内容格式不正确，请联系订阅源提供者更新内容。"
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "订阅源连接超时，请检查网络或稍后重试。"
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return "网络不可用，请检查网络连接后重试。"
            case .cannotFindHost, .dnsLookupFailed:
                return "无法找到订阅源服务器，请检查地址和网络后重试。"
            case .cannotConnectToHost:
                return "无法连接订阅源服务器，请检查网络或稍后重试。"
            case .networkConnectionLost:
                return "订阅源连接已中断，请检查网络后重试。"
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired:
                return "无法与订阅源建立安全连接，请联系订阅源提供者检查证书或服务配置。"
            case .appTransportSecurityRequiresSecureConnection:
                return "订阅源未满足安全连接要求，请联系订阅源提供者检查地址或服务配置。"
            case .badURL, .unsupportedURL:
                return "订阅源地址无效，请检查地址后重试。"
            case .badServerResponse:
                return "订阅源响应异常，请稍后重试或联系订阅源提供者。"
            case .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse:
                return "订阅源返回的内容无法读取，请联系订阅源提供者。"
            case .cancelled:
                return "订阅源加载已取消，请重试。"
            default:
                return "暂时无法连接订阅源，请检查网络后重试。"
            }
        }

        return "暂时无法加载订阅源，请稍后重试或联系订阅源提供者。"
    }

    /// 将错误转为更具体的描述，方便排查问题
    static func detailedErrorDescription(_ error: Error) -> String {
        if let fetchError = error as? LiveParsePluginIndexFetchError {
            switch fetchError {
            case .nonJSONResponse(let diagnostics):
                return "返回的不是 JSON。\(responseDiagnosticsDescription(diagnostics))"
            case .decodingFailed(let diagnostics, let decodingError):
                return "\(detailedDecodingErrorDescription(decodingError))。\(responseDiagnosticsDescription(diagnostics))"
            }
        }

        if let decodingError = error as? DecodingError {
            return detailedDecodingErrorDescription(decodingError)
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "请求超时"
            case .notConnectedToInternet:
                return "无网络连接"
            case .cannotFindHost:
                return "无法解析域名"
            case .secureConnectionFailed:
                return "SSL 连接失败"
            default:
                return "网络错误(\(urlError.code.rawValue)): \(urlError.localizedDescription)"
            }
        }

        return error.localizedDescription
    }

    private static func detailedDecodingErrorDescription(_ decodingError: DecodingError) -> String {
        switch decodingError {
        case .typeMismatch(let type, let context):
            return "类型不匹配: 期望 \(type), 路径 \(codingPathDescription(context.codingPath))"
        case .valueNotFound(let type, let context):
            return "缺少值: \(type), 路径 \(codingPathDescription(context.codingPath))"
        case .keyNotFound(let key, let context):
            return "缺少字段: \(key.stringValue), 路径 \(codingPathDescription(context.codingPath))"
        case .dataCorrupted(let context):
            return "数据损坏: \(context.debugDescription), 路径 \(codingPathDescription(context.codingPath))"
        @unknown default:
            return decodingError.localizedDescription
        }
    }

    private static func responseDiagnosticsDescription(_ diagnostics: LiveParsePluginIndexResponseDiagnostics) -> String {
        let statusText = diagnostics.statusCode.map(String.init) ?? "n/a"
        let contentTypeText = diagnostics.contentType ?? "unknown"
        return "URL \(diagnostics.url.absoluteString), HTTP \(statusText), Content-Type \(contentTypeText), 响应片段 \(diagnostics.bodyPreview)"
    }

    private static func codingPathDescription(_ codingPath: [CodingKey]) -> String {
        let path = codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? "<root>" : path
    }

    // MARK: - Timeout Helper

    /// 纯网络拉取(不触碰 @Observable 状态),标 nonisolated 让 @MainActor 调用方 await 时
    /// 挂起到后台执行,不阻塞主线程;resume 后状态写回在主线程完成。
    @concurrent
    nonisolated private func fetchIndexWithTimeout(url: URL) async throws -> LiveParseRemotePluginIndex {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + indexFetchTimeout
        let fetch = Task { [updater] in
            let index = try await updater.fetchIndex(url: url)
            try Task.checkCancellation()
            return index
        }
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            fetch.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            do {
                let index = try await fetch.value
                try Task.checkCancellation()
                return index
            } catch {
                try Task.checkCancellation()
                if fetch.isCancelled { throw URLError(.timedOut) }
                throw error
            }
        } onCancel: {
            fetch.cancel()
            timer.cancel()
        }
    }

}
