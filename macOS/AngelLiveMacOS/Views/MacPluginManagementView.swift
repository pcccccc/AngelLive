import AppKit
import SharedAssets
import SwiftUI
import AngelLiveCore

/// 安装、更新和延迟卸载仍由共享服务持有。
struct MacPluginManagementView: View {
    var addedSourceURLs: [String] = []

    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginInstallConsentService.self) private var consent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selection: String?
    @State private var searchText = ""
    @State private var searchFocusRequest = 0
    @State private var showSources = false
    @State private var showAddSource = false
    @State private var loginPluginID: String?
    @State private var consentHostID = UUID()
    @State private var consentOrigin: MacPluginConsentOrigin?
    @State private var operationTask: Task<Void, Never>?
    @State private var refreshCoordinator = ManualRefreshCoordinator()
    @State private var lastChecked: Date?
    @State private var preparationError: String?
    @State private var pendingPreparationIDs: [String] = []
    @State private var recentSuccessIDs: Set<String> = []
    @State private var undoRegistration = MacPluginUndoRegistration()
    @State private var isCommittingUninstall = false

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var installedIDs: [String] {
        availability.installedPluginIds.filter { $0 != manager.pendingUninstallPluginId }
    }
    private func discoverySourceLabels(for allDiscoveredItems: [MacManagedPlugin]) -> [String: String] {
        let sources = Set(allDiscoveredItems.compactMap(\.sourceURL))
        guard sources.count > 1 else { return [:] }
        let byHost = Dictionary(grouping: sources) { URL(string: $0)?.host() ?? "" }
        var labels: [String: String] = [:]
        for source in sources {
            guard let url = URL(string: source), let host = url.host() else { continue }
            let tail = url.pathComponents.filter { $0 != "/" }.suffix(2).joined(separator: "/")
            labels[source] = byHost[host, default: []].count > 1 && !tail.isEmpty ? "\(host)/\(tail)" : host
        }
        let labelCounts = Dictionary(grouping: labels.values, by: { $0 }).mapValues(\.count)
        return Dictionary(uniqueKeysWithValues: allDiscoveredItems.compactMap { item in
            guard let source = item.sourceURL, let label = labels[source], labelCounts[label] == 1 else { return nil }
            return (item.id, label)
        })
    }
    private var canOperate: Bool {
        operationTask == nil && !isCommittingUninstall && !manager.isManagementBusy && !consent.isPresenting
    }
    private var retryUpdateIDs: [String] {
        guard pendingPreparationIDs.isEmpty, manager.installBatch.failedPluginIds.isEmpty else { return [] }
        return manager.updateBatch.failedPluginIds
    }
    private var successfulIDs: Set<String> {
        Set(manager.updateBatch.outcomes.compactMap { $0.value == .updated ? $0.key : nil })
            .union(manager.installBatch.outcomes.compactMap { $0.value == .installed ? $0.key : nil })
    }

    // Prime Core's revision-checked caches from the settings row. Only read the
    // thread-safe local inventory here. Catalog and action state stay on MainActor.
    @concurrent
    nonisolated static func prepareLocalMetadata(pluginIDs: [String], manager: PluginSourceManager) async {
        for id in Set(pluginIDs) {
            guard !Task.isCancelled else { return }
            _ = manager.installedVersion(for: id)
        }
        guard !Task.isCancelled else { return }
        _ = LiveParseJSPlatformManager.availablePlatforms
    }

    var body: some View {
        let query = self.query
        let installedIDs = self.installedIDs
        let installedSet = Set(installedIDs)
        let sources = sourceByPluginID()
        let installedItems = installedIDs.map { makeItem($0, sources: sources) }.filter { matches($0, query: query) }
        let allDiscoveredItems = manager.remotePlugins.compactMap { remote -> MacManagedPlugin? in
            guard remote.id != manager.pendingUninstallPluginId, !installedSet.contains(remote.id),
                  manager.installedVersion(for: remote.id) == nil else {
                return nil
            }
            return makeItem(remote.id, remote: remote, sources: sources)
        }
        let discoveredItems = allDiscoveredItems.filter { matches($0, query: query) }
        let visibleItems = installedItems + discoveredItems
        let visibleIDs = visibleItems.map(\.id)
        let selectedItem = visibleItems.first { $0.id == selection }
        let updates = installedIDs.filter { manager.hasUpdate(for: $0) }
        let canOperate = self.canOperate
        let retryUpdateIDs = self.retryUpdateIDs
        let sourceFailures = manager.sourceURLs.filter { manager.health(for: $0).isFailed }
        let isChecking = manager.isFetchingIndex || manager.isCheckingUpdates || refreshCoordinator.isRefreshing
        let hasTaskFailures = preparationError != nil || manager.errorMessage != nil ||
            !manager.updateBatch.failedPluginIds.isEmpty || !manager.installBatch.failedPluginIds.isEmpty
        let state = PluginManagementSummaryState.resolve(
            isRunning: manager.activeInstallationCount > 0,
            hasTaskFailures: hasTaskFailures, updateCount: updates.count,
            isChecking: isChecking, hasSourceFailures: !sourceFailures.isEmpty,
            isVerifiedCurrent: manager.isVerifiedCurrent(installedPluginIds: installedIDs)
        )
        let showsHeaderUpdateAll = state.showsInstalledHeaderUpdateAll(
            searchIsEmpty: query.isEmpty, isChecking: isChecking,
            updateIDs: updates, retryUpdateIDs: retryUpdateIDs
        )
        VStack(spacing: 0) {
            MacPluginManagementHeader(
                searchText: $searchText, searchFocusRequest: searchFocusRequest,
                showSources: $showSources, showAddSource: $showAddSource,
                canOperate: canOperate, state: state, sourceFailureCount: sourceFailures.count,
                lastChecked: lastChecked, preparationError: preparationError,
                installedIDs: installedIDs, retryUpdateIDs: retryUpdateIDs, update: { update(updates) },
                retry: retry, check: check, stop: stop,
                reloadCatalog: { await reloadCatalog(force: true) }, commitPending: commitPending
            )
            HSplitView {
                MacPluginSidebar(
                    selection: $selection, installed: installedItems, discovered: discoveredItems,
                    installedCount: installedIDs.count, query: query,
                    discoverySourceLabels: discoverySourceLabels(for: allDiscoveredItems),
                    canOperate: canOperate,
                    hasSourceFailures: !sourceFailures.isEmpty,
                    updateCount: updates.count, updateAll: showsHeaderUpdateAll ? { update(updates) } : nil,
                    recentSuccessIDs: recentSuccessIDs,
                    clearSearch: { searchText = "" }, addSource: { showAddSource = true },
                    retrySources: check,
                    refreshSources: performManualCheck,
                    action: perform, uninstall: { stageUninstall($0, order: visibleIDs) },
                    login: { loginPluginID = $0 }
                )
                .frame(
                    minWidth: MacPluginLayout.sidebarMinimumWidth,
                    idealWidth: MacPluginLayout.sidebarIdealWidth,
                    maxWidth: MacPluginLayout.sidebarIdealWidth
                )
                .frame(maxHeight: .infinity)
                if let selectedItem {
                    MacPluginDetail(
                        item: selectedItem, canOperate: canOperate,
                        isSuccessful: recentSuccessIDs.contains(selectedItem.id),
                        action: { perform(selectedItem, $0) },
                        uninstall: { stageUninstall(selectedItem.id, order: visibleIDs) },
                        login: { loginPluginID = selectedItem.id }
                    )
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    .id(selectedItem.id)
                } else {
                    MacPluginEmptyState(
                        title: query.isEmpty ? "选择一个插件" : "没有匹配的插件",
                        message: query.isEmpty ? "在左侧查看插件详情和可用操作。" : "请尝试其他名称或清除搜索。",
                        icon: query.isEmpty ? .puzzle : .puzzleSearch,
                        tone: .neutral, surface: .page,
                        actionTitle: query.isEmpty ? nil : "清除搜索",
                        action: query.isEmpty ? nil : { searchText = "" }
                    )
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            MacPluginManagementFooter(
                pendingName: manager.pendingUninstallPluginId.map { manager.managementDisplayName(for: $0) },
                deadline: manager.pendingUninstallDeadline,
                closeDisabled: consent.isPresenting, undo: undoUninstall, close: close
            )
        }
        .environment(\.macPluginConsentHost, consentHostID)
        .environment(\.macPluginConsentOrigin, $consentOrigin)
        .background(.background)
        .toolbarVisibility(.hidden, for: .windowToolbar)
        .frame(
            minWidth: MacPluginLayout.sheetMinimumWidth,
            idealWidth: MacPluginLayout.sheetIdealWidth,
            minHeight: MacPluginLayout.sheetMinimumHeight,
            idealHeight: MacPluginLayout.sheetIdealHeight
        )
        .interactiveDismissDisabled(consent.isPresenting)
        .focusedSceneValue(\.pluginManagementActions, MacPluginManagementActions(
            canUpdate: canOperate && !updates.isEmpty,
            canCheck: canOperate && !manager.sourceURLs.isEmpty && !isChecking,
            canAddSource: canOperate, canShowSources: !consent.isPresenting,
            canSearch: !consent.isPresenting,
            canUninstall: canOperate && selectedItem?.installed == true,
            update: { update(updates) }, check: check,
            addSource: { showSources = false; showAddSource = true },
            showSources: { showAddSource = false; showSources = true },
            search: { searchFocusRequest += 1 },
            uninstall: { if let selectedItem { stageUninstall(selectedItem.id, order: visibleIDs) } }
        ))
        .onExitCommand(perform: escape)
        .sheet(isPresented: Binding(
            get: { loginPluginID != nil }, set: { if !$0 { loginPluginID = nil } }
        )) {
            NavigationStack { MacAccountManagementView(recoveryPluginIDs: loginPluginID.map { [$0] }) }
                .macSettingsSheetPresentation()
                .frame(minWidth: 600, minHeight: 480)
        }
        .onAppear { consent.presentationDidAppear(consentHostID) }
        .task {
            if addedSourceURLs.isEmpty { await reloadCatalog() }
        }
        .onChange(of: visibleIDs, initial: true) { _, ids in
            guard !ids.contains(where: { $0 == selection }) else { return }
            let candidate = discoveredItems.first { item in
                guard let source = item.sourceURL else { return false }
                return addedSourceURLs.contains(source)
            }
            selection = candidate?.id ?? ids.first
        }
        .onChange(of: consent.isPresenting) { _, presenting in
            if presenting {
                showSources = false
                showAddSource = false
            }
        }
        .onChange(of: successfulIDs) { previous, current in
            recentSuccessIDs.formUnion(current.subtracting(previous))
        }
        .task(id: recentSuccessIDs) {
            guard !recentSuccessIDs.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
            recentSuccessIDs = []
        }
        .onChange(of: manager.pendingUninstallPluginId) { previous, pending in
            // The timer commits independently. Explicit commits refresh their own result.
            if previous != nil, pending == nil, undoRegistration.action != nil {
                clearUndo()
                Task { await availability.refresh() }
            }
        }
        .onDisappear {
            let pending = manager.pendingUninstallPluginId
            let needsRefresh = undoRegistration.action != nil
            clearUndo()
            if !isCommittingUninstall, pending != nil || needsRefresh {
                Task { [manager, availability] in
                    if let pending, manager.pendingUninstallPluginId == pending {
                        await manager.commitPendingUninstallAsync()
                    }
                    await availability.refresh()
                }
            }
            consent.presentationDidDisappear(consentHostID)
            operationTask?.cancel()
            refreshCoordinator.cancel()
        }
    }

    private func sourceByPluginID() -> [String: String] {
        var result: [String: String] = [:]
        for source in manager.sourceURLs {
            for item in manager.catalogPlugins(forSourceURLs: [source]) where result[item.id] == nil {
                result[item.id] = source
            }
        }
        return result
    }

    private func makeItem(
        _ id: String, remote: RemotePluginDisplayItem? = nil, sources: [String: String]
    ) -> MacManagedPlugin {
        let isInstalled = remote == nil && manager.installedVersion(for: id) != nil
        let resolvedRemote = remote ?? (isInstalled ? manager.latestDisplayItem(for: id) : nil) ?? manager.remotePlugins.first { $0.id == id }
        let source = (isInstalled ? manager.latestSourceURL(for: id) : nil) ?? sources[id]
        return MacManagedPlugin(
            id: id, name: manager.managementDisplayName(for: id), sourceURL: source,
            remote: resolvedRemote, installed: isInstalled
        )
    }

    private func matches(_ item: MacManagedPlugin, query: String) -> Bool {
        query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
            || item.id.localizedCaseInsensitiveContains(query)
    }

    private func perform(_ item: MacManagedPlugin, _ buttonID: UUID?) {
        if item.installed { update([item.id]); return }
        guard canOperate else { return }
        operationTask = Task {
            defer {
                consentOrigin = nil
                operationTask = nil
            }
            guard await commitPending(), !Task.isCancelled else { return }
            consentOrigin = buttonID.map { MacPluginConsentOrigin(buttonID: $0, pluginID: item.id) }
            preparationError = nil
            pendingPreparationIDs = []
            if item.remote == nil {
                await reloadCatalog()
                guard !Task.isCancelled else { return }
                guard manager.remotePlugins.contains(where: { $0.id == item.id }) else {
                    pendingPreparationIDs = [item.id]
                    preparationError = "当前来源没有这个插件，请刷新来源后重试。"
                    return
                }
            }
            _ = await manager.installPlugins(pluginIds: [item.id], sourceURLs: item.sourceURL.map { [$0] })
            await availability.refresh()
            guard !Task.isCancelled else { return }
            await manager.refreshCatalogFromLoadedSources()
        }
    }

    private func update(_ ids: [String]) {
        let installed = Set(installedIDs)
        let ids = ids.filter { installed.contains($0) && manager.hasUpdate(for: $0) }
        guard canOperate, !ids.isEmpty else { return }
        operationTask = Task {
            defer { operationTask = nil }
            guard await commitPending(), !Task.isCancelled else { return }
            preparationError = nil
            pendingPreparationIDs = []
            _ = await manager.updateAllPlugins(pluginIds: ids)
            await availability.refresh()
            guard !Task.isCancelled else { return }
            await manager.refreshCatalogFromLoadedSources()
        }
    }

    private func retry(_ updateIDs: [String]) {
        if !pendingPreparationIDs.isEmpty || !manager.installBatch.failedPluginIds.isEmpty {
            let ids = pendingPreparationIDs.isEmpty ? manager.installBatch.failedPluginIds : pendingPreparationIDs
            guard canOperate else { return }
            operationTask = Task {
                defer { operationTask = nil }
                guard await commitPending(), !Task.isCancelled else { return }
                preparationError = nil
                await manager.fetchAllSourceIndexes(force: true)
                guard !Task.isCancelled else { return }
                guard ids.allSatisfy({ id in manager.remotePlugins.contains { $0.id == id } }) else {
                    pendingPreparationIDs = ids
                    preparationError = "无法准备安装，部分插件已不在当前来源中。请刷新来源后重试。"
                    return
                }
                pendingPreparationIDs = []
                _ = await manager.installPlugins(pluginIds: ids)
                await availability.refresh()
            }
        } else if !updateIDs.isEmpty {
            update(updateIDs)
        } else { check() }
    }

    private func stop() {
        if consent.isPresenting { consent.resolve(false) }
        operationTask?.cancel()
    }

    private func check() {
        guard canOperate, !manager.sourceURLs.isEmpty else { return }
        refreshCoordinator.trigger {
            await executeManualCheck()
        }
    }

    @MainActor
    private func performManualCheck() async {
        guard canOperate, !manager.sourceURLs.isEmpty else { return }
        await refreshCoordinator.refresh {
            await executeManualCheck()
        }
    }

    @MainActor
    private func executeManualCheck() async {
        manager.errorMessage = nil
        preparationError = nil
        pendingPreparationIDs = []
        manager.updateBatch.clearResult()
        manager.installBatch.clearResult()
        await reloadCatalog(force: true)
    }

    private func reloadCatalog(force: Bool = false) async {
        guard !manager.isManagementBusy else { return }
        await manager.fetchAllSourceIndexes(force: force)
        guard !Task.isCancelled else { return }
        lastChecked = Date()
    }

    private func stageUninstall(_ id: String, order: [String]) {
        guard canOperate else { return }
        if manager.pendingUninstallPluginId != nil {
            // Core's synchronous staging API would otherwise commit the previous intent inline.
            operationTask = Task {
                defer { operationTask = nil }
                guard await commitPending(), !Task.isCancelled else { return }
                registerUninstall(id, order: order)
            }
        } else {
            registerUninstall(id, order: order)
        }
    }

    private func registerUninstall(_ id: String, order: [String]) {
        let index = order.firstIndex(of: id)
        guard manager.pendingUninstallPluginId == nil, manager.stageUninstall(pluginId: id) else { return }
        if selection == id, let index {
            selection = order.dropFirst(index + 1).first ?? order.prefix(index).last
        }
        undoRegistration.action = undoUninstall
        undoManager?.removeAllActions(withTarget: undoRegistration)
        undoManager?.registerUndo(withTarget: undoRegistration,
                                  selector: #selector(MacPluginUndoRegistration.undo(_:)), object: nil)
        undoManager?.setActionName("卸载插件")
    }

    private func undoUninstall() {
        guard manager.pendingUninstallDeadline != nil, let id = manager.pendingUninstallPluginId else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3)) {
            manager.undoPendingUninstall()
            selection = id
        }
        clearUndo()
    }

    private func clearUndo() {
        undoManager?.removeAllActions(withTarget: undoRegistration)
        undoRegistration.action = nil
    }

    private func commitPending() async -> Bool {
        guard !isCommittingUninstall else { return false }
        guard manager.pendingUninstallPluginId != nil else { return true }
        isCommittingUninstall = true
        defer { isCommittingUninstall = false }
        clearUndo()
        let success = await manager.commitPendingUninstallAsync()
        await availability.refresh()
        return success
    }

    private func close() {
        guard !consent.isPresenting, !isCommittingUninstall else { return }
        guard manager.pendingUninstallPluginId != nil else { dismiss(); return }
        Task {
            guard await commitPending(), !consent.isPresenting else { return }
            dismiss()
        }
    }

    private func escape() {
        if consent.isPresenting { consent.resolve(false) }
        else if showAddSource { showAddSource = false }
        else if showSources { showSources = false }
        else if !searchText.isEmpty { searchText = "" }
        else { close() }
    }
}

@MainActor
private final class MacPluginUndoRegistration: NSObject {
    var action: (() -> Void)?
    @objc func undo(_ object: Any?) { action?() }
}

/// 添加或编辑播放列表。添加前必须解析成功；名称必填，图标可选。
@MainActor
struct MacPlaylistEditorView: View {
    // 存储层会在写入预览缓存前通知目录变更。跨窗口只等待同一实例的保存。
    private static var pendingEdits: [UUID: Task<Void, Never>] = [:]

    static func waitForSave(id: UUID) async {
        if let pending = pendingEdits[id] { await pending.value }
    }

    enum Mode {
        case add(sourceURL: String, preview: PlaylistPreview)
        case edit(PlaylistInstance)
    }

    enum IconState: Equatable { case none, loading, loaded, failed }

    let mode: Mode

    @Environment(\.dismiss) private var dismiss

    @State private var sourceURL: String
    @State private var name: String
    @State private var iconURL: String
    @State private var fetchedPreview: (source: String, preview: PlaylistPreview)?
    @State private var previewError: String?
    @State private var previewTask: Task<Void, Never>?
    @State private var iconState: IconState = .none
    @State private var isSaving = false
    @State private var saveError: String?

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .add(let url, let preview):
            _sourceURL = State(initialValue: url)
            _name = State(initialValue: preview.title ?? "")
            _iconURL = State(initialValue: "")
        case .edit(let instance):
            _sourceURL = State(initialValue: instance.sourceURL)
            _name = State(initialValue: instance.name)
            _iconURL = State(initialValue: instance.iconURL ?? "")
        }
    }

    private var editingInstance: PlaylistInstance? {
        if case .edit(let instance) = mode { return instance }
        return nil
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedIcon: String { iconURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedSource: String { sourceURL.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var preview: PlaylistPreview? {
        if case .add(let url, let preview) = mode, trimmedSource == url { return preview }
        guard let fetchedPreview, fetchedPreview.source == trimmedSource else { return nil }
        return fetchedPreview.preview
    }

    private var isLoadingPreview: Bool { previewTask != nil }

    private var sourceChanged: Bool {
        guard let editingInstance else { return true }
        return trimmedSource != editingInstance.sourceURL
    }

    private var hasChanges: Bool {
        guard let editingInstance else { return true }
        return trimmedName != editingInstance.name
            || trimmedIcon != (editingInstance.iconURL ?? "")
            || sourceChanged
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && hasChanges && !isSaving && !isLoadingPreview
            && (!sourceChanged || preview != nil)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    PanelIconTile {
                        MacPlaylistIcon(
                            instance: nil,
                            name: trimmedName.isEmpty ? (preview?.title ?? "播") : trimmedName,
                            previewIconURL: iconState == .loaded ? trimmedIcon : nil,
                            size: 20
                        )
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(trimmedName.isEmpty ? (preview?.title ?? "播放列表") : trimmedName)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Text(previewSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if isLoadingPreview {
                        ProgressView("正在读取播放列表").labelsHidden().controlSize(.small)
                    } else if sourceChanged, preview == nil, previewError == nil {
                        Button("读取预览", action: loadPreview)
                            .disabled(trimmedSource.isEmpty)
                    }
                }
            }

            Section {
                TextField("地址", text: $sourceURL)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(loadPreview)
                TextField("平台名称", text: $name, prompt: Text("请输入名称"))
                    .textFieldStyle(.roundedBorder)
                TextField("图标地址（可选）", text: $iconURL)
                    .textFieldStyle(.roundedBorder)
            } footer: {
                Text(iconFooter)
            }

            if let previewError {
                Section {
                    PluginSourceErrorCard(title: "无法读取播放列表", message: previewError)
                    Button("重试", systemImage: "arrow.clockwise", action: loadPreview)
                        .disabled(isLoadingPreview)
                }
            }

            if let saveError {
                Section {
                    PluginSourceErrorCard(title: "无法保存", message: saveError)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .navigationTitle(editingInstance == nil ? "添加播放列表" : "编辑播放列表")
        .macSettingsPage(
            editingInstance == nil ? "添加播放列表" : "编辑播放列表",
            closeTitle: "取消",
            closeDisabled: isSaving,
            placesActionsAfterClose: true
        ) {
            Button(editingInstance == nil ? "添加" : "保存") { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .task(id: trimmedIcon) { await loadIcon() }
        .onChange(of: trimmedSource) { _, _ in
            cancelPreview()
            fetchedPreview = nil
            previewError = nil
            saveError = nil
        }
        .onDisappear(perform: cancelPreview)
    }

    private var previewSummary: String {
        if isLoadingPreview { return "正在读取播放列表…" }
        if let preview { return "\(preview.channelCount) 个频道 · \(preview.groupCount) 个分组" }
        if previewError != nil { return "未能读取播放列表" }
        return "M3U 播放列表"
    }

    private var iconFooter: String {
        switch iconState {
        case .failed: "图标无法加载，将使用默认图标。内容由你添加的播放列表提供。"
        case .loading: "正在加载图标…"
        default: "图标留空时使用名称首字。内容由你添加的播放列表提供。"
        }
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
    }

    private func loadPreview() {
        let source = trimmedSource
        guard sourceChanged, !source.isEmpty, preview == nil, !isLoadingPreview, !isSaving else { return }
        previewError = nil
        previewTask = Task {
            defer { if !Task.isCancelled { previewTask = nil } }
            do {
                let result = try await PlaylistPlatformService.shared.preview(sourceURL: source)
                guard !Task.isCancelled, source == trimmedSource else { return }
                fetchedPreview = (source, result)
            } catch {
                guard !Task.isCancelled, source == trimmedSource else { return }
                previewError = PlaylistPlatformService.userMessage(for: error)
            }
        }
    }

    private func loadIcon() async {
        let requestedIcon = trimmedIcon
        guard !requestedIcon.isEmpty else {
            iconState = .none
            return
        }
        iconState = .loading
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        let loaded = await Self.fetchIcon(requestedIcon)
        guard !Task.isCancelled, requestedIcon == trimmedIcon else { return }
        iconState = loaded ? .loaded : .failed
    }

    @concurrent
    nonisolated private static func fetchIcon(_ url: String) async -> Bool {
        await PlaylistIconCache.fetch(iconURL: url)
    }

    @concurrent
    nonisolated private static func reservedPlatformNames() async -> Set<String> {
        Set(LiveParseJSPlatformManager.availablePlatforms
            .filter { !PlaylistPlatformIdentity.isPlaylist($0.pluginId) }
            .map(\.displayName)).union([DirectStreamPlatformIdentity.displayName])
    }

    private func save() {
        guard canSave else { return }
        let editingID = editingInstance?.id
        if let editingID, Self.pendingEdits[editingID] != nil {
            saveError = "此播放列表正在保存，请稍后再试。"
            return
        }
        let name = trimmedName
        let iconURL = trimmedIcon
        let sourceURL = trimmedSource
        let seed = sourceChanged ? preview : nil
        saveError = nil
        isSaving = true
        let saveTask = Task { @MainActor in
            defer {
                if let editingID { Self.pendingEdits[editingID] = nil }
                isSaving = false
            }
            do {
                let store = PlaylistInstanceStore.shared
                let reserved = await Self.reservedPlatformNames()
                let instance: PlaylistInstance
                if let editingInstance {
                    instance = try await store.updateAsync(
                        id: editingInstance.id, name: name, iconURL: iconURL,
                        sourceURL: sourceURL, reservedNames: reserved
                    )
                } else {
                    instance = try await store.addAsync(
                        name: name, iconURL: iconURL,
                        sourceURL: sourceURL, reservedNames: reserved
                    )
                }
                if let seed {
                    await PlaylistPlatformService.shared.seed(seed, for: instance)
                }
                dismiss()
            } catch {
                saveError = (error as? LocalizedError)?.errorDescription ?? "无法保存播放列表。"
            }
        }
        if let editingID { Self.pendingEdits[editingID] = saveTask }
    }
}
