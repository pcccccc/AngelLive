import SwiftUI
import SharedAssets
import AngelLiveCore

struct PluginManagementView: View {
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginInstallationCoordinator.self) private var installation
    @Environment(PluginInstallConsentService.self) private var consent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let entry: PluginInstallationEntry
    private let isPresentedModally: Bool
    private let onPlayDirectStream: ((LiveModel) -> Void)?
    @State private var player = LiveRoomNavigationState()
    @State private var pendingRoom: LiveModel?
    @State private var searchText = ""
    @State private var showAddSource = false
    @State private var showSources = false
    @State private var detail: ManagedPluginItem?
    @State private var loginPluginID: String?
    @State private var didPrepare = false
    @State private var context = PluginInstallationContext()
    @State private var consentHostID = UUID()
    @State private var operationTask: Task<Void, Never>?
    @State private var installedItems: [ManagedPluginItem] = []
    @State private var discoveredItems: [ManagedPluginItem] = []
    @State private var installedInventory: [ManagedPluginItem] = []
    @State private var discoveredInventory: [ManagedPluginItem] = []
    @State private var catalog = PluginManagementCatalog()
    @State private var stagedUninstallID: String?
    @State private var stagingTask: Task<Void, Never>?
    @State private var hiddenInstalledIDs: Set<String> = []
    @State private var highlightedIDs: Set<String> = []
    @State private var feedback = PluginManagementFeedback()
    @State private var recordedInstallSuccessIDs: Set<String>?
    @State private var lastChecked: Date?
    @State private var refreshTask: Task<Void, Never>?
    @State private var pullRefreshBridge = AngelHaloRefreshBridge()
    @State private var playlistCount = PlaylistInstanceStore.shared.all().count
    @ScaledMetric(relativeTo: .subheadline) private var undoTextLineHeight: CGFloat = 20

    init(
        entry: PluginInstallationEntry = .management,
        isPresentedModally: Bool = false,
        onPlayDirectStream: ((LiveModel) -> Void)? = nil
    ) {
        self.entry = entry
        self.isPresentedModally = isPresentedModally
        self.onPlayDirectStream = onPlayDirectStream
    }
    private var canOperate: Bool {
        operationTask == nil && stagingTask == nil && !manager.isManagementBusy
            && !installation.isPreparing && !installation.isInstalling
    }
    private var consentLocked: Bool { consent.isPresenting(for: consentHostID) }
    private var consentButtonID: UUID? {
        guard consentLocked, let origin = feedback.consentOrigin, origin.matches(consent.pendingReason) else { return nil }
        switch origin.surface {
        case .row:
            guard detail == nil,
                  installedItems.contains(where: { $0.id == origin.itemID }) || discoveredItems.contains(where: { $0.id == origin.itemID }) else { return nil }
        case .detail:
            guard detail?.id == origin.itemID else { return nil }
        }
        return origin.buttonID
    }
    private var installSuccessfulIDs: Set<String> { Set(manager.installBatch.pluginIds.filter { manager.installBatch.outcomes[$0] == .installed }) }
    private var updateSuccessfulIDs: Set<String> { Set(manager.updateBatch.pluginIds.filter { manager.updateBatch.outcomes[$0] == .updated }) }
    private var itemAnimation: Animation { reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4) }

    private var observedItems: [ManagedPluginItem] {
        let items = installedInventory + discoveredInventory
        guard let detail, !items.contains(where: { $0.id == detail.id }) else { return items }
        return items + [detail]
    }

    var body: some View {
        if let onPlayDirectStream {
            managementList(play: onPlayDirectStream)
        } else {
            managementList { player.navigate(to: $0) }
                .modifier(DirectStreamPlayerDestination(player: player))
        }
    }

    private func managementList(play: @escaping (LiveModel) -> Void) -> some View {
        let searchIsEmpty = searchQuery.isEmpty
        let searching = !searchIsEmpty
        let loadingDiscovery = installation.isPreparing || manager.isFetchingIndex
        let pendingUninstallID = manager.pendingUninstallPluginId
        let updates = installedInventory.filter {
            $0.pluginID != pendingUninstallID && !hiddenInstalledIDs.contains($0.pluginID) &&
                $0.row.action.updateVersion != nil
        }
        let updateIDs = updates.map(\.pluginID)
        let statusCard = PluginManagementStatusCard(
            manager: manager, installedItems: installedInventory, updates: updates, scopeSourceURLs: context.sourceURLs,
            isPreparing: installation.isPreparing, isInstalling: installation.isInstalling,
            preparationTitle: context.preparationTitle,
            preparationError: context.errorMessage, lastChecked: lastChecked,
            canOperate: canOperate, canStop: operationTask != nil,
            update: { update($0) }, retryInstall: retryInstall, check: check,
            retryPreparation: retryPreparation, stop: stop
        )
        let showsHeaderUpdateAll = statusCard.state.showsInstalledHeaderUpdateAll(
            searchIsEmpty: searchIsEmpty, isChecking: statusCard.isChecking,
            updateIDs: updateIDs, retryUpdateIDs: statusCard.retryUpdateIDs
        )
        let sourceRowFailureCount = manager.sourceURLs.filter { manager.health(for: $0).isFailed }.count
        let sourceRowCount: LocalizedStringKey = sourceRowFailureCount > 0
            ? "\(sourceRowFailureCount) 个异常"
            : "\(manager.sourceURLs.count + playlistCount + StreamBookmarkService.shared.bookmarks.count)"
        return List {
            Section {
                statusCard
                    .background {
                        AngelHaloRefreshIndicator(
                            isRefreshing: false,
                            bridge: pullRefreshBridge
                        )
                        .frame(width: 0, height: 0)
                    }
            }.listRowInsets(PluginManagementLayout.zeroInsets)
            if let urls = context.sourceURLs {
                PluginInstallationScopeNotice(sourceURLs: urls, showAll: showAllSources, retry: retrySource)
            }
            if !searching || !installedItems.isEmpty {
                PluginInstalledSection(
                    items: installedItems, highlightedIDs: highlightedIDs, searchIsEmpty: searchIsEmpty,
                    canOperate: canOperate, updateAllCount: showsHeaderUpdateAll ? updateIDs.count : nil,
                    updateAll: showsHeaderUpdateAll ? { update(updateIDs) } : nil,
                    open: { detail = $0 }, action: { perform($0, buttonID: $1) },
                    uninstall: stageUninstall, login: { if canOperate { loginPluginID = $0 } }
                )
            }
            if !searching || !discoveredItems.isEmpty || loadingDiscovery {
                Section {
                    PluginDiscoveryShelf(
                        items: discoveredItems, isLoading: loadingDiscovery,
                        hasSources: !(context.sourceURLs ?? manager.sourceURLs).isEmpty,
                        sourcesVerified: !(context.sourceURLs ?? manager.sourceURLs).isEmpty && (context.sourceURLs ?? manager.sourceURLs).allSatisfy { if case .healthy = manager.health(for: $0) { true } else { false } },
                        searchIsEmpty: searchIsEmpty, canOperate: canOperate,
                        open: { detail = $0 }, action: { perform($0, buttonID: $1) }, addSource: { showAddSource = true }
                    )
                } header: {
                    PluginManagementSectionHeading(
                        title: "发现", subtitle: "来自你的订阅源",
                        actionTitle: searchIsEmpty && discoveredItems.count > 1 ? "全部安装" : nil,
                        actionDisabled: !canOperate, action: installAll, includesSectionSpacing: true
                    )
                }
                .listRowInsets(PluginManagementLayout.zeroInsets).listRowBackground(Color.clear)
            } else if installedItems.isEmpty {
                Section {
                    PluginManagementEmptyState(
                        title: "没有匹配的插件", message: "请尝试其他搜索词。", icon: .puzzleSearch, tone: .neutral
                    )
                } header: {
                    PluginManagementSectionGap()
                }
                .listRowInsets(PluginManagementLayout.zeroInsets)
                .listRowBackground(Color.clear)
            }
            Section {
                Button { showSources = true } label: {
                    HStack(spacing: PluginManagementLayout.iconTextSpacing) {
                        PluginManagementToolIcon(icon: .link, palette: .skyCyan)
                        Text("来源").foregroundStyle(.primary).lineLimit(1)
                        Spacer()
                        HStack(spacing: 4) {
                            if sourceRowFailureCount > 0 {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(.orange)
                                    .accessibilityHidden(true)
                            }
                            Text(sourceRowCount)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }.frame(minHeight: PluginManagementLayout.minimumTarget).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("plugins.sources")
                .disabled(!canOperate)
                .listRowInsets(EdgeInsets(top: PluginManagementLayout.itemSpacing, leading: PluginManagementLayout.contentInset, bottom: PluginManagementLayout.itemSpacing, trailing: PluginManagementLayout.contentInset))
            } header: { PluginManagementSectionGap() }
              footer: { PluginManagementFooter(text: "下拉页面检查更新") }
            .listRowInsets(PluginManagementLayout.zeroInsets)
        }
        .listStyle(.insetGrouped).listSectionSpacing(0)
        .environment(\.defaultMinListHeaderHeight, 0)
        .tint(PluginManagementLayout.primaryAction)
        .environment(feedback)
        .environment(\.pluginConsentButtonID, consentButtonID)
        .contentMargins(.top, PluginManagementLayout.itemSpacing, for: .scrollContent)
        .contentMargins(.bottom, max(44, undoTextLineHeight * 2) + 8 + PluginManagementLayout.itemSpacing,
                        for: .scrollContent)
        // Background content sits outside the list's environment modifiers, so inject explicitly.
        .background { PluginManagementRowUpdates(items: observedItems).environment(feedback) }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索插件")
        .navigationTitle("插件").navigationBarTitleDisplayMode(.large).tabBarHidden()
        .navigationBarBackButtonHidden(consentLocked).interactiveDismissDisabled(consentLocked)
        .pluginInstallConsentAlert(consent, isActive: { consentLocked && detail == nil && consentButtonID == nil })
        .toolbar {
            if isPresentedModally {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(consentLocked)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddSource = true
                } label: {
                    KubaiMenuTemplateImages.shared.image(.plus, strokeWidth: 2.2, displayScale: displayScale)
                }
                .accessibilityLabel("添加来源")
                .accessibilityIdentifier("plugins.addSource")
                .disabled(!canOperate)
            }
        }
        .overlay(alignment: .bottom) {
            PluginPendingUninstallOverlay(animation: itemAnimation, reduceMotion: reduceMotion, undo: undoUninstall)
        }
        .task {
            consent.presentationDidAppear(consentHostID)
            await prepareIfNeeded()
            guard !Task.isCancelled else { return }
            refreshCatalog()
        }
        .onDisappear {
            finishUninstallOnExit()
            consent.presentationDidDisappear(consentHostID)
            operationTask?.cancel()
            refreshTask?.cancel(); refreshTask = nil
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { finishUninstallOnExit() } }
        .onChange(of: searchText) { _, _ in applySearch() }
        .onChange(of: context.sourceURLs) { _, _ in refreshCatalog() }
        .onChange(of: manager.sourceURLs) { _, _ in refreshCatalog() }
        .onChange(of: manager.sourceHealth) { _, _ in
            if !manager.isFetchingIndex { refreshCatalog() }
        }
        .onChange(of: manager.catalogPlugins(forSourceURLs: context.sourceURLs).map(ObjectIdentifier.init)) { _, _ in
            refreshCatalog()
        }
        .onChange(of: manager.latestRemoteItemsByPluginId) { _, _ in
            refreshCatalog()
        }
        .onChange(of: availability.installedPluginIds) { old, new in
            let previous = Set(old)
            let current = Set(new)
            highlightedIDs.formUnion(current.subtracting(previous))
            reconcileInventory(ids: current.symmetricDifference(previous))
        }
        .task(id: highlightedIDs) {
            guard !highlightedIDs.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            highlightedIDs = []
        }
        .onChange(of: installSuccessfulIDs) { _, _ in recordInstallSuccess() }
        .onChange(of: updateSuccessfulIDs) { old, new in feedback.recentSuccessIDs.formUnion(new.subtracting(old)) }
        .task(id: feedback.recentSuccessIDs) {
            guard !feedback.recentSuccessIDs.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
            feedback.recentSuccessIDs = []
            feedback.recentInstallIDs = []
            refreshItems()
        }
        .onChange(of: manager.pendingUninstallPluginId) { old, _ in
            guard let old, old == stagedUninstallID else { return }
            stagedUninstallID = nil
            Task { await refreshAfterUninstall(old) }
        }
        .onChange(of: canOperate) { _, ready in
            if ready && !didPrepare {
                refreshTask = Task { await prepareIfNeeded(); guard !Task.isCancelled else { return }; refreshCatalog() }
            }
        }
        .refreshable {
            guard !pullRefreshBridge.isRefreshing else { return }
            pullRefreshBridge.beginRefreshing()
            defer {
                pullRefreshBridge.endRefreshing()
            }
            await AngelHaloRefreshPacing.run(
                scrollViewIDProvider: { pullRefreshBridge.scrollViewID },
                onWillComplete: { outcome in
                    pullRefreshBridge.willComplete(outcome: outcome)
                },
                operation: {
                    await refresh(force: true)
                    let urls = context.sourceURLs ?? manager.sourceURLs
                    let allSourcesFailed = !urls.isEmpty && urls.allSatisfy { manager.health(for: $0).isFailed }
                    return (context.errorMessage != nil || allSourcesFailed) ? .failure : .success
                }
            )
        }
        .sourceAddSheet(isPresented: $showAddSource, onPlayDirectStream: play) { urls in
            manager.installBatch.clearResult()
            context.useSources(urls)
            searchText = ""
            check()
        }
        .sheet(isPresented: $showSources, onDismiss: {
            guard let room = pendingRoom else { return }
            pendingRoom = nil
            play(room)
        }) {
            NavigationStack {
                PluginSourceListView { room in
                    pendingRoom = room
                    showSources = false
                }
            }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(item: $detail) { item in
            NavigationStack {
                PluginManagementDetailView(
                    item: item, canOperate: canOperate,
                    consentHostID: consentHostID, action: { perform(item, buttonID: $0, surface: .detail) },
                    uninstall: { stageUninstall($0); detail = nil }
                )
            }
            .pluginInstallConsentAlert(consent, isActive: { consentLocked && detail?.id == item.id && consentButtonID == nil })
            .environment(feedback)
            .environment(\.pluginConsentButtonID, consentButtonID)
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            .interactiveDismissDisabled(consentLocked)
        }
        .sheet(isPresented: Binding(get: { loginPluginID != nil }, set: { if !$0 { loginPluginID = nil } })) {
            NavigationStack { PlatformAccountLoginView(recoveryPluginIDs: loginPluginID.map { [$0] }) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            playlistCount = PlaylistInstanceStore.shared.all().count
        }
    }

    private func prepareIfNeeded() async {
        guard !didPrepare, canOperate else { return }
        didPrepare = true
        guard await commitPending(), !Task.isCancelled else { return }
        await installation.prepare(entry, context: context, manager: manager)
        if !Task.isCancelled { lastChecked = Date() }
    }
    private func refreshItems() {
        recordInstallSuccess()
        let installed = Set(availability.installedPluginIds)
        let retained = retainedDiscoveryIDs
        let installedSnapshot = availability.installedPluginIds.map(makeInstalledItem)
        let discoveredSnapshot = catalog.items.filter {
            retained.contains($0.pluginID) || (!installed.contains($0.pluginID) && manager.installedVersion(for: $0.pluginID) == nil)
        }
        if installedInventory != installedSnapshot { installedInventory = installedSnapshot }
        if discoveredInventory != discoveredSnapshot { discoveredInventory = discoveredSnapshot }
        applySearch()
    }

    private func refreshCatalog() {
        catalog = PluginManagementCatalog(manager: manager, scope: context.sourceURLs, feedback: feedback)
        refreshItems()
    }

    private func makeInstalledItem(_ id: String) -> ManagedPluginItem {
        let remote = catalog.item(for: id)
        let latestRemote = manager.latestDisplayItem(for: id)
        let latestSource = manager.latestSourceURL(for: id)
        return ManagedPluginItem(pluginID: id, name: manager.managementDisplayName(for: id),
                                 sourceURL: latestSource ?? remote?.sourceURL,
                                 remote: latestRemote ?? remote?.remote, namespace: .installed,
                                 row: feedback.row(for: id, namespace: .installed))
    }

    private var retainedDiscoveryIDs: Set<String> {
        let batch = manager.installBatch
        let waiting = batch.isRunning ? batch.pluginIds.filter { batch.outcomes[$0] == nil } : []
        return feedback.recentInstallIDs.union(waiting)
    }

    private func reconcileInventory(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        recordInstallSuccess()
        let installed = Set(availability.installedPluginIds)
        let retained = retainedDiscoveryIDs
        var local = installedInventory
        var remote = discoveredInventory
        for id in ids {
            let isInstalled = installed.contains(id)
            local.replacePlugin(id, with: isInstalled ? makeInstalledItem(id) : nil) { $0.pluginID < $1.pluginID }
            let appearsInDiscovery = retained.contains(id) || (!isInstalled && manager.installedVersion(for: id) == nil)
            remote.replacePlugin(id, with: appearsInDiscovery ? catalog.item(for: id) : nil) {
                catalog.positions[$0.pluginID, default: .max] < catalog.positions[$1.pluginID, default: .max]
            }
        }
        if installedInventory != local { installedInventory = local }
        if discoveredInventory != remote { discoveredInventory = remote }
        applySearch()
    }

    private var searchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func applySearch() {
        let query = searchQuery
        func matches(_ item: ManagedPluginItem) -> Bool {
            query.isEmpty || item.name.localizedCaseInsensitiveContains(query) || item.pluginID.localizedCaseInsensitiveContains(query)
        }
        let pending = manager.pendingUninstallPluginId
        let installed = installedInventory.filter { $0.pluginID != pending && !hiddenInstalledIDs.contains($0.pluginID) && matches($0) }
        let discovered = discoveredInventory.filter(matches)
        withAnimation(itemAnimation) {
            if installedItems != installed { installedItems = installed }
            if discoveredItems != discovered { discoveredItems = discovered }
        }
    }
    private func recordInstallSuccess() {
        let previous = recordedInstallSuccessIDs
        let current = installSuccessfulIDs
        guard previous != current else { return }
        recordedInstallSuccessIDs = current
        guard let previous else { return }
        let completed = current.subtracting(previous)
        feedback.recentSuccessIDs.formUnion(completed)
        feedback.recentInstallIDs.formUnion(completed)
    }

    private func perform(_ item: ManagedPluginItem, buttonID: UUID?, surface: PluginActionConsentOrigin.Surface = .row) {
        guard canOperate else { return }
        let origin = buttonID.map { PluginActionConsentOrigin(buttonID: $0, itemID: item.id, pluginID: item.pluginID, surface: surface) }
        if manager.installedVersion(for: item.pluginID) != nil {
            update([item.pluginID], consentOrigin: origin)
            return
        }
        operationTask = Task {
            defer { feedback.consentOrigin = nil; operationTask = nil; refreshItems() }
            guard await commitPending(), !Task.isCancelled else { return }
            feedback.consentOrigin = origin
            await installation.install(pluginIds: [item.pluginID], sourceURLs: item.sourceURL.map { [$0] } ?? context.sourceURLs, manager: manager, availability: availability)
        }
    }
    private func update(_ ids: [String], consentOrigin: PluginActionConsentOrigin? = nil) {
        guard canOperate, !ids.isEmpty else { return }
        operationTask = Task {
            defer { feedback.consentOrigin = nil; operationTask = nil; refreshItems() }
            guard await commitPending(), !Task.isCancelled else { return }
            feedback.consentOrigin = consentOrigin
            _ = await manager.updateAllPlugins(pluginIds: ids)
            await availability.refresh()
            await manager.refreshCatalogFromLoadedSources()
        }
    }
    private func retryInstall() {
        guard canOperate else { return }
        operationTask = Task {
            defer { operationTask = nil; refreshItems() }
            guard await commitPending(), !Task.isCancelled else { return }
            await installation.retryFailed(manager: manager, availability: availability)
        }
    }
    private func installAll() {
        guard canOperate else { return }
        let candidates = catalog.items.map(\.pluginID)
        let sourceURLs = context.sourceURLs
        operationTask = Task {
            defer { operationTask = nil; refreshItems() }
            guard await commitPending(), !Task.isCancelled else { return }
            let ids = candidates.filter { manager.installedVersion(for: $0) == nil }
            guard !ids.isEmpty else { return }
            await installation.install(pluginIds: ids, sourceURLs: sourceURLs, manager: manager, availability: availability)
        }
    }
    private func stop() { if consentLocked { consent.resolve(false) }; operationTask?.cancel() }
    private func check() {
        refreshTask?.cancel()
        refreshTask = Task { await refresh(force: true) }
    }
    private func retryPreparation() {
        guard canOperate else { return }
        refreshTask?.cancel()
        refreshTask = Task {
            guard await commitPending(), !Task.isCancelled, canOperate else { return }
            await installation.prepare(entry, context: context, manager: manager)
            guard !Task.isCancelled else { return }
            lastChecked = Date(); refreshCatalog()
        }
    }
    private func retrySource(_ url: String) {
        guard canOperate else { return }
        refreshTask?.cancel()
        refreshTask = Task {
            guard await commitPending(), !Task.isCancelled, canOperate else { return }
            await installation.retrySource(url, context: context, manager: manager)
            guard !Task.isCancelled else { return }
            lastChecked = Date(); refreshCatalog()
        }
    }
    private func showAllSources() { context.showAllSources(); searchText = ""; check() }
    private func refresh(force: Bool = true) async {
        guard canOperate, await commitPending(), !Task.isCancelled, canOperate else { return }
        if let urls = context.sourceURLs {
            await installation.prepare(.sources(urls), context: context, manager: manager, resetsResult: false)
        } else {
            await manager.fetchAllSourceIndexes(force: force)
        }
        guard !Task.isCancelled else { return }
        lastChecked = Date()
        refreshCatalog()
    }

    private func stageUninstall(_ id: String, origin: PluginInstalledSection.UninstallOrigin = .action) {
        guard canOperate else { return }
        stagingTask = Task {
            defer { stagingTask = nil }
            if let previous = manager.pendingUninstallPluginId, previous != id {
                guard await commitPending() else { return }
            }
            guard !manager.isManagementBusy, await manager.deferredUninstall.stageUninstallAsync(pluginId: id) else {
                applySearch()
                return
            }
            @MainActor func removeRow() {
                stagedUninstallID = id
                hiddenInstalledIDs.insert(id)
                installedItems.removeAll { $0.pluginID == id }
            }
            if origin == .swipe { removeRow() }
            else { withAnimation(itemAnimation) { removeRow() } }
        }
    }

    private func undoUninstall() {
        guard let id = manager.pendingUninstallPluginId, manager.pendingUninstallDeadline != nil else { return }
        stagedUninstallID = nil
        manager.undoPendingUninstall()
        hiddenInstalledIDs.remove(id)
        applySearch()
    }

    private func finishUninstallOnExit() {
        guard stagingTask != nil || manager.pendingUninstallPluginId != nil else { return }
        Task { [stagingTask] in
            await stagingTask?.value
            _ = await commitPending()
        }
    }

    private func commitPending() async -> Bool {
        guard let id = manager.pendingUninstallPluginId else { return true }
        let needsRefresh = stagedUninstallID == id
        stagedUninstallID = nil
        let committed = await manager.commitPendingUninstallAsync()
        if needsRefresh { await refreshAfterUninstall(id) }
        return committed
    }

    private func refreshAfterUninstall(_ id: String) async {
        await availability.refresh()
        if manager.pendingUninstallPluginId != id { hiddenInstalledIDs.remove(id) }
        reconcileInventory(ids: [id])
    }
}

extension View {
    func pluginInstallationSheet(
        presentation: Binding<PluginInstallationPresentation?>,
        availability: PluginAvailabilityService,
        manager: PluginSourceManager,
        installation: PluginInstallationCoordinator,
        consent: PluginInstallConsentService
    ) -> some View {
        modifier(PluginInstallationSheet(
            presentation: presentation, availability: availability, manager: manager,
            installation: installation, consent: consent
        ))
    }
}

/// Deep-link and cloud installations live above the tabs, outside a navigation stack.
private struct PluginInstallationSheet: ViewModifier {
    @Binding var presentation: PluginInstallationPresentation?
    let availability: PluginAvailabilityService
    let manager: PluginSourceManager
    let installation: PluginInstallationCoordinator
    let consent: PluginInstallConsentService
    @State private var player = LiveRoomNavigationState()
    @State private var pendingRoom: LiveModel?
    @Namespace private var namespace

    func body(content: Content) -> some View {
        content
            .sheet(item: $presentation, onDismiss: {
                guard let room = pendingRoom else { return }
                pendingRoom = nil
                player.navigate(to: room, hasNavigationStack: false)
            }) { item in
                NavigationStack {
                    PluginManagementView(entry: item.entry, isPresentedModally: true) { room in
                        pendingRoom = room
                        presentation = nil
                    }
                }
                .id(item.id)
                .environment(availability)
                .environment(manager)
                .environment(installation)
                .environment(consent)
            }
            .roomPlayerZoomCover(player, namespace: namespace) { route in
                DetailPlayerView(route).roomEntryTransition(route.animation)
            }
    }
}

private struct PluginManagementCatalog {
    private(set) var items: [ManagedPluginItem] = []
    private(set) var positions: [String: Int] = [:]

    init() {}

    init(manager: PluginSourceManager, scope: [String]?, feedback: PluginManagementFeedback) {
        var sourcesByID: [String: String] = [:]
        for url in scope ?? manager.sourceURLs {
            for plugin in manager.catalogPlugins(forSourceURLs: [url]) where sourcesByID[plugin.id] == nil {
                sourcesByID[plugin.id] = url
            }
        }
        for plugin in manager.catalogPlugins(forSourceURLs: scope) where positions[plugin.id] == nil {
            positions[plugin.id] = items.count
            items.append(ManagedPluginItem(pluginID: plugin.id, name: plugin.displayName,
                                           sourceURL: sourcesByID[plugin.id], remote: plugin, namespace: .catalog,
                                           row: feedback.row(for: plugin.id, namespace: .catalog)))
        }
    }

    func item(for pluginID: String) -> ManagedPluginItem? {
        positions[pluginID].map { items[$0] }
    }
}

private extension Array where Element == ManagedPluginItem {
    mutating func replacePlugin(_ id: String, with item: ManagedPluginItem?,
                                orderedBy precedes: (ManagedPluginItem, ManagedPluginItem) -> Bool) {
        if let index = firstIndex(where: { $0.pluginID == id }) {
            if let item { self[index] = item } else { remove(at: index) }
        } else if let item {
            let index = firstIndex { precedes(item, $0) } ?? endIndex
            insert(item, at: index)
        }
    }
}

private struct PluginPendingUninstallOverlay: View {
    @Environment(PluginSourceManager.self) private var manager
    let animation: Animation
    let reduceMotion: Bool
    let undo: () -> Void

    var body: some View {
        Group {
            if let id = manager.pendingUninstallPluginId, manager.pendingUninstallDeadline != nil {
                PluginUninstallUndoBar(name: manager.managementDisplayName(for: id),
                                       deadline: manager.pendingUninstallDeadline, undo: undo)
                    .id(id)
                    .padding(.horizontal, PluginManagementLayout.pageInset)
                    .padding(.bottom, PluginManagementLayout.itemSpacing)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(animation, value: manager.pendingUninstallDeadline)
    }
}
