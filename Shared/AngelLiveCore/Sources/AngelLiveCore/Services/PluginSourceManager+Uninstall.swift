import Foundation

extension PluginSourceManager {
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

    // MARK: - 删除订阅源及关联插件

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

    // MARK: - 卸载插件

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
}
