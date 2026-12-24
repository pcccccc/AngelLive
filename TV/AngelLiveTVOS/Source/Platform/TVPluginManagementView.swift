import SwiftUI
import AngelLiveCore

/// Keep the catalog, source drawer and reversible uninstall in one focus hierarchy.
struct TVPluginManagementView: View {
    let pluginSourceManager: PluginSourceManager
    let pluginAvailability: PluginAvailabilityService
    let onClose: () -> Void

    #if DEBUG
    private var audit: TVPluginInstallAuditFixture?

    init(audit: TVPluginInstallAuditFixture, onClose: @escaping () -> Void) {
        self.init(pluginSourceManager: audit.manager, pluginAvailability: audit.availability, onClose: onClose)
        self.audit = audit
    }
    #endif

    @State private var consentService = PluginInstallConsentService()
    @Environment(AppState.self) private var appViewModel
    @State private var selectedPlugin: TVPluginSelection?
    @State private var showSources = false
    @State private var returnToSourcesWhenIdle = false
    @State private var showAddSource = false
    @State private var loadedCatalog = false
    @State private var operationInProgress = false
    @State private var focusToRestore: TVPluginFocus = .summary
    @State private var lastManagementFocus: TVPluginFocus = .summary
    @FocusState private var focusedAction: TVPluginFocus?
    @State private var deferredUninstall: PluginDeferredUninstall
    @State private var stagingUninstall: Task<Void, Never>?
    @State private var hasChecked = false
    @State private var installedIDs: [String] = []
    @State private var availableIDs: [String] = []
    @State private var seenInstallSuccesses: Set<String> = []
    @State private var seenUpdateSuccesses: Set<String> = []
    @State private var completionDeadlines: [String: ContinuousClock.Instant] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var installableIDs: [String] {
        availableIDs.filter { pluginSourceManager.installedVersion(for: $0) == nil }
    }

    private var managementIsVisible: Bool {
        selectedPlugin == nil && !showSources && !showAddSource
    }

    private var showsConsent: Bool {
        consentService.isPresenting && managementIsVisible
    }

    private var stopBatchAction: (() -> Void)? {
        let batch = pluginSourceManager.installBatch
        guard TVPluginStatus.isInstallingAll(manager: pluginSourceManager),
              batch.isAwaitingConsent, batch.currentPluginId != nil else { return nil }
        return stopOperation
    }

    init(pluginSourceManager: PluginSourceManager, pluginAvailability: PluginAvailabilityService,
         onClose: @escaping () -> Void = {}) {
        self.pluginSourceManager = pluginSourceManager
        self.pluginAvailability = pluginAvailability
        self.onClose = onClose
        // The television's remote undo affordance has its own six-second window.
        _deferredUninstall = State(initialValue: PluginDeferredUninstall(
            delay: .seconds(6),
            canUninstall: { id in
                pluginSourceManager.installedVersion(for: id) != nil && !pluginSourceManager.isManagementBusy
            },
            uninstallAsync: { id in
                guard await pluginSourceManager.uninstallPluginAsync(pluginId: id) else { return }
                await PluginAppGroupSync.syncToAppGroupAsync()
                await pluginAvailability.refresh()
            }
        ))
    }

    var body: some View {
        let nextCompletionDeadline = completionDeadlines.values.min()
        content
            .toolbar(.hidden, for: .navigationBar)
            .ignoresSafeArea()
            .background { TVCanvasBackground() }
            .preferredColorScheme(.dark)
            .overlay {
                if showsConsent {
                    TVPluginConsentSurface(consent: consentService, stopBatch: stopBatchAction)
                        .id(pluginSourceManager.installBatch.currentPluginId)
                }
            }
            .interactiveDismissDisabled()
            .tvBackCommand(enabled: managementIsVisible) {
                guard managementIsVisible else { return }
                if consentService.isPresenting { consentService.resolve(false) } else { closeManagement() }
            }
            .modifier(TVPluginFocusObserver(focus: $focusedAction) { previous, focus in
                guard managementIsVisible, !showsConsent, let focus else { return }
                if previous != nil { returnToSourcesWhenIdle = false }
                lastManagementFocus = focus
            })
            .onChange(of: showsConsent) { wasShowing, isShowing in
                if isShowing {
                    focusToRestore = lastManagementFocus
                } else if wasShowing {
                    restoreManagementFocus(focusToRestore)
                }
            }
            .task(id: nextCompletionDeadline) {
                guard let nextCompletionDeadline else { return }
                let clock = ContinuousClock()
                do { try await clock.sleep(until: nextCompletionDeadline) }
                catch { return }
                guard !Task.isCancelled else { return }
                let now = clock.now
                withAnimation(TVMotion.shelfGraduation(reduceMotion: reduceMotion)) {
                    completionDeadlines = completionDeadlines.filter { $0.value > now }
                    rebuildCatalog()
                }
            }
            .onChange(of: installSuccesses) { rebuildCatalog() }
            .onChange(of: updateSuccesses) { rebuildCatalog() }
            .onChange(of: pluginAvailability.catalogRevision) { rebuildCatalog() }
            .onChange(of: pluginSourceManager.sourceURLs) { hasChecked = false }
            .onChange(of: pluginSourceManager.remotePlugins.map(\.id)) { rebuildCatalog() }
            .onChange(of: pluginSourceManager.latestRemoteItemsByPluginId) { rebuildCatalog() }
            .onChange(of: pluginSourceManager.installBatch.isRunning) { _, running in
                if !running { rebuildCatalog() }
            }
            .fullScreenCover(item: $selectedPlugin, onDismiss: {
                restoreManagementFocus(deferredUninstall.pendingUninstallDeadline == nil ? focusToRestore : .undo)
            }) { selection in
                TVPluginDetailView(pluginID: selection.id, manager: pluginSourceManager,
                    availability: pluginAvailability,
                    performAction: performPluginAction, install: installPlugin, uninstall: stageUninstall,
                    onClose: { selectedPlugin = nil })
                    .environment(appViewModel)
                    .environment(consentService)
            }
            .fullScreenCover(isPresented: $showAddSource, onDismiss: { restoreManagementFocus(focusToRestore) }) {
                TVPluginSourceInputView(onAdded: refreshAfterSourceAdded)
                    .environment(appViewModel)
            }
            .onDisappear {
                if managementIsVisible {
                    consentService.endPresentation()
                    flushUninstall()
                }
            }
            .background {
                TVPluginConsentLifetime(consent: consentService)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private var content: some View {
        #if DEBUG
        if audit != nil { page(host: nil) } else { hostPage }
        #else
        hostPage
        #endif
    }

    private var hostPage: some View {
        TVPluginHostDataReader { page(host: $0) }
            .onChange(of: readyAutoAction) { runPendingActionIfReady() }
    }

    // Keep the request pending while a form, a detail cover or another installation owns the UI.
    private var readyAutoAction: PluginManagementAutoAction? {
        guard loadedCatalog, managementIsVisible, !operationInProgress,
              !consentService.isPresenting, !pluginSourceManager.isManagementBusy else { return nil }
        return appViewModel.pendingPluginManagementAction
    }

    private func runPendingActionIfReady() {
        guard let action = readyAutoAction else { return }
        appViewModel.pendingPluginManagementAction = nil
        startOperation { await runAutoAction(action) }
    }

    private func catalogIsEmpty(personalSourceCount: Int) -> Bool {
        pluginSourceManager.sourceURLs.isEmpty && installedIDs.isEmpty &&
            availableIDs.isEmpty && personalSourceCount == 0
    }

    private func page(host: TVPluginHostData?) -> some View {
        let personalSourceCount = host?.personalSourceCount ?? 0
        let isEmpty = catalogIsEmpty(personalSourceCount: personalSourceCount)
        let personalOnly = personalSourceCount > 0 && pluginSourceManager.sourceURLs.isEmpty &&
            installedIDs.isEmpty && availableIDs.isEmpty
        let initialFocus: TVPluginFocus = isEmpty ? .addSource : (personalOnly ? .sources : catalogFocus)
        let blocked = showSources || showsConsent
        return GeometryReader { geometry in
            ZStack {
                ZStack(alignment: .bottom) {
                    catalog(host: host, isEmpty: isEmpty)
                    undoNotice
                }
                .defaultFocus($focusedAction, initialFocus)
                .animation(TVMotion.detailCrossfade(reduceMotion: reduceMotion),
                           value: deferredUninstall.pendingUninstallDeadline)
                .disabled(blocked)
                .allowsHitTesting(!blocked)
                .accessibilityHidden(blocked)

                if showSources {
                    TVSurface.drawerScrim
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if showSources {
                        TVPluginSourcesDrawer(manager: pluginSourceManager, isPreview: host == nil,
                            onClose: closeSources, refreshAll: { startOperation { await reloadCatalog(force: true) } },
                            refreshCatalog: refreshAfterSourceAdded,
                            refreshAfterMutation: refreshAfterMutation, commitUninstall: commitUninstall)
                            .tvPlayerPanelFrame(in: geometry.size)
                            .transition(.tvRightDrawerTransition(reduceMotion: reduceMotion))
                    }
                }
                .allowsHitTesting(showSources)
                .accessibilityHidden(!showSources)
            }
        }
        .task { await prepareCatalog() }
        .onChange(of: deferredUninstall.pendingUninstallPluginId) { rebuildCatalog() }
        .onChange(of: deferredUninstall.pendingUninstallDeadline) { _, deadline in
            if deadline == nil, (focusedAction ?? lastManagementFocus) == .undo {
                restoreManagementFocus(isEmpty ? .addSource : focusToRestore)
            }
        }
        .onChange(of: showSources) { _, showing in
            guard !showing else { return }
            // The source button is disabled until its refresh finishes.
            returnToSourcesWhenIdle = pluginSourceManager.isManagementBusy
            if !returnToSourcesWhenIdle { restoreManagementFocus(isEmpty ? .addSource : .sources) }
        }
        .onChange(of: pluginSourceManager.isManagementBusy) { _, busy in
            guard !busy else { return }
            if returnToSourcesWhenIdle {
                returnToSourcesWhenIdle = false
                restoreManagementFocus(isEmpty ? .addSource : .sources)
            } else if focusedAction == nil {
                restoreManagementFocus(isEmpty ? .addSource : lastManagementFocus)
            }
        }
    }

    @ViewBuilder
    private var undoNotice: some View {
        if let id = deferredUninstall.pendingUninstallPluginId,
           let deadline = deferredUninstall.pendingUninstallDeadline {
            TVPluginUndoNotice(name: pluginSourceManager.managementDisplayName(for: id),
                deadline: deadline, undo: undoUninstall, focus: $focusedAction)
                .frame(maxWidth: .infinity)
                .focusSection()
                .padding(.horizontal, TVPluginLayout.pageMargin)
                .padding(.bottom, TVLayout.verticalSafeArea)
                .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
        }
    }

    private func catalog(host: TVPluginHostData?, isEmpty: Bool) -> some View {
        let canStart = host != nil && !operationInProgress && !pluginSourceManager.isManagementBusy
        let availableCount = installableIDs.count
        return ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: TVPluginLayout.sectionSpacing) {
                    TVPluginManagementHeader(manager: pluginSourceManager, ids: installedIDs,
                        availableCount: availableCount, hasChecked: hasChecked, canStart: canStart,
                        personalSourceCount: host?.personalSourceCount ?? 0, isEmpty: isEmpty, focus: $focusedAction,
                        summaryAction: performSummaryAction, sources: openSources, addSource: openAddSource)
                    if !availableIDs.isEmpty {
                        VStack(alignment: .leading, spacing: TVPluginLayout.headingSpacing) {
                            discoveryHeading(count: availableCount)
                            grid(installed: false, host: host)
                        }
                    }
                    if !installedIDs.isEmpty {
                        VStack(alignment: .leading, spacing: TVPluginLayout.headingSpacing) {
                            if !availableIDs.isEmpty { installedHeading }
                            grid(installed: true, host: host)
                        }
                    }
                    if !isEmpty { catalogFeedback }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, TVPluginLayout.pageMargin)
                .padding(.top, TVPluginLayout.topMargin)
                .padding(.bottom, TVPluginLayout.topMargin)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
            if isEmpty {
                TVPluginEmptyGuide(addSource: openAddSource, focus: $focusedAction,
                    error: pluginSourceManager.errorMessage)
                    .disabled(!canStart)
            }
        }
    }

    private func discoveryHeading(count: Int) -> some View {
        HStack(alignment: .center, spacing: 18) {
            HStack(alignment: .center, spacing: 12) {
                Text("发现新插件")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Text("\(count)")
                    .font(TVTypography.badge)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(.white.opacity(0.10), in: Capsule(style: .continuous))
            }
            .accessibilityElement(children: .combine)
            if TVPluginStatus.showsInstallAll(manager: pluginSourceManager, count: count) {
                TVPluginInstallAllButton(manager: pluginSourceManager, count: count,
                    installAll: installAllAvailable, stop: stopOperation)
                    .focused($focusedAction, equals: .installAll)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 52)
        .focusSection()
    }

    private var installedHeading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("已安装")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white.opacity(0.60))
            Text("\(installedIDs.count)")
                .font(TVTypography.badge)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.42))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func grid(installed: Bool, host: TVPluginHostData?) -> some View {
        TVPluginGrid(ids: installed ? installedIDs : availableIDs, installed: installed, host: host,
            completingIDs: Set(completionDeadlines.keys), manager: pluginSourceManager,
            availability: pluginAvailability, focus: $focusedAction, open: openPlugin, action: performPluginAction)
    }

    @ViewBuilder
    private var catalogFeedback: some View {
        if let message = pluginSourceManager.errorMessage {
            TVPluginEmptyState(title: "操作未完成", message: TVPluginStatus.failureReason(message))
        } else if installedIDs.isEmpty && availableIDs.isEmpty {
            let failures = TVPluginStatus.sourceFailures(manager: pluginSourceManager)
            if pluginSourceManager.isFetchingIndex || pluginSourceManager.isCheckingUpdates {
                ProgressView("正在读取来源").font(TVTypography.body)
            } else if !failures.isEmpty {
                TVPluginEmptyState(title: failures.count == pluginSourceManager.sourceURLs.count
                    ? "来源无法读取" : "部分来源无法读取", message: "请在来源中检查连接并刷新。")
            } else if pluginSourceManager.sourceURLs.isEmpty {
                TVPluginEmptyState(title: "已添加来源", message: "在「来源」中编辑直链和播放列表，或前往「平台」选择播放。")
            } else {
                TVPluginEmptyState(title: "没有可安装的插件", message: "可以在来源中刷新目录。")
            }
        }
    }

    private var catalogFocus: TVPluginFocus {
        if let id = availableIDs.first {
            return TVPluginStatus.canFocusInstallAll(manager: pluginSourceManager, count: installableIDs.count)
                ? .installAll : .available(id)
        }
        return installedIDs.first.map(TVPluginFocus.installed) ?? .summary
    }

    private func prepareCatalog() async {
        guard !Task.isCancelled else { return }
        guard !loadedCatalog else { rebuildCatalog(); return }
        loadedCatalog = true
        seenInstallSuccesses = installSuccesses
        seenUpdateSuccesses = updateSuccesses
        rebuildCatalog()
        let firstFocus = catalogFocus
        if firstFocus != .summary { restoreManagementFocus(firstFocus) }
        #if DEBUG
        if audit != nil {
            pluginSourceManager.consentRequester = consentService
            hasChecked = true
            return
        }
        #endif
        if appViewModel.pendingPluginManagementAction != nil {
            runPendingActionIfReady()
        } else {
            await reloadCatalog()
            guard !Task.isCancelled, focusedAction == nil || focusedAction == firstFocus else { return }
            if catalogFocus != .summary { restoreManagementFocus(catalogFocus) }
        }
    }

    private func rebuildCatalog() {
        let installs = installSuccesses
        let updates = updateSuccesses
        let completed = installs.subtracting(seenInstallSuccesses).union(updates.subtracting(seenUpdateSuccesses))
        seenInstallSuccesses = installs
        seenUpdateSuccesses = updates
        let deadline = ContinuousClock().now.advanced(by: TVPluginLayout.completionFeedbackDuration)
        for id in completed { completionDeadlines[id] = deadline }

        let pending = deferredUninstall.pendingUninstallPluginId
        // Availability refreshes once per batch. Surface activated entries as soon as their checkmark expires.
        let completing = Set(availableIDs).intersection(completionDeadlines.keys)
        var installed = Set(pluginAvailability.installedPluginIds).union(installs)
        #if DEBUG
        // Include successes from earlier batches without refreshing the host's shared catalog.
        if audit != nil { installed.formUnion(pluginSourceManager.remotePlugins.map(\.id)) }
        #endif
        installedIDs = installed.filter {
            $0 != pending && !completing.contains($0) && pluginSourceManager.installedVersion(for: $0) != nil
        }.sorted()
        availableIDs = pluginSourceManager.remotePlugins.compactMap { item in
            let id = item.id
            guard id != pending, completing.contains(id) || pluginSourceManager.installedVersion(for: id) == nil
            else { return nil }
            return id
        }
        if let focus = focusedAction {
            restoreManagementFocus(focus)
        } else if lastManagementFocus == .installAll {
            restoreManagementFocus(.installAll)
        }
    }

    private func openPlugin(_ id: String) {
        guard !operationInProgress, !pluginSourceManager.installBatch.isRunning, !consentService.isPresenting else { return }
        #if DEBUG
        if audit != nil {
            if pluginSourceManager.installedVersion(for: id) == nil { installPlugin(id) }
            return
        }
        #endif
        flushUninstall()
        focusToRestore = pluginSourceManager.installedVersion(for: id) == nil ? .available(id) : .installed(id)
        selectedPlugin = TVPluginSelection(id: id)
    }

    private func restoreManagementFocus(_ target: TVPluginFocus) {
        guard managementIsVisible, !consentService.isPresenting else { return }
        let destination: TVPluginFocus
        switch target {
        case .installed(let id) where !installedIDs.contains(id):
            destination = availableIDs.contains(id) ? .available(id) : catalogFocus
        case .available(let id) where installedIDs.contains(id): destination = .installed(id)
        case .available(let id) where !availableIDs.contains(id): destination = catalogFocus
        case .installAll where !TVPluginStatus.canFocusInstallAll(manager: pluginSourceManager, count: installableIDs.count):
            destination = installableIDs.first.map(TVPluginFocus.available) ?? catalogFocus
        case .undo where deferredUninstall.pendingUninstallDeadline == nil: destination = catalogFocus
        default: destination = target
        }
        if focusedAction != destination { focusedAction = destination }
    }

    private func openSources() {
        guard !operationInProgress, !pluginSourceManager.isManagementBusy, !consentService.isPresenting else { return }
        flushUninstall()
        withAnimation(TVMotion.drawerPresent(reduceMotion: reduceMotion)) { showSources = true }
    }

    private func closeSources() {
        withAnimation(TVMotion.drawerDismiss(reduceMotion: reduceMotion)) { showSources = false }
    }

    private func openAddSource() {
        guard !operationInProgress, !pluginSourceManager.isManagementBusy, !consentService.isPresenting else { return }
        flushUninstall()
        focusToRestore = .addSource
        showAddSource = true
    }

    private func closeManagement() {
        loadedCatalog = false
        consentService.endPresentation()
        flushUninstall()
        onClose()
    }

    private func stageUninstall(_ id: String) {
        guard selectedPlugin?.id == id, stagingUninstall == nil,
              let index = installedIDs.firstIndex(of: id) else { return }
        let neighbor = index + 1 < installedIDs.count ? installedIDs[index + 1] :
            (index > 0 ? installedIDs[index - 1] : nil)
        stagingUninstall = Task { [deferredUninstall] in
            defer { stagingUninstall = nil }
            guard await deferredUninstall.stageUninstallAsync(pluginId: id), selectedPlugin?.id == id else { return }
            focusToRestore = neighbor.map(TVPluginFocus.installed) ?? .summary
            withAnimation(TVMotion.shelfGraduation(reduceMotion: reduceMotion)) { rebuildCatalog() }
            selectedPlugin = nil
        }
    }

    private func commitUninstall() async {
        await flushUninstall()?.value
    }

    @discardableResult
    private func flushUninstall() -> Task<Void, Never>? {
        guard stagingUninstall != nil || deferredUninstall.pendingUninstallPluginId != nil ||
                pluginSourceManager.pendingUninstallPluginId != nil else { return nil }
        // A replacement can be waiting for the previous removal. Retain both intents through dismissal.
        return Task { [stagingUninstall, deferredUninstall, pluginSourceManager] in
            await stagingUninstall?.value
            await deferredUninstall.commitPendingUninstallAsync()
            await pluginSourceManager.commitPendingUninstallAsync()
        }
    }

    private func undoUninstall() {
        guard let id = deferredUninstall.pendingUninstallPluginId else { return }
        guard let deadline = deferredUninstall.pendingUninstallDeadline, deadline > .now else {
            flushUninstall()
            return
        }
        deferredUninstall.undoPendingUninstall()
        withAnimation(TVMotion.shelfGraduation(reduceMotion: reduceMotion)) { rebuildCatalog() }
        focusToRestore = .installed(id)
        focusedAction = .installed(id)
    }

    private func performSummaryAction() {
        let state = TVPluginStatus.resolve(manager: pluginSourceManager, ids: installedIDs, hasChecked: hasChecked)
        switch state {
        case .running: stopOperation()
        case .failed:
            let failedUpdates = TVPluginStatus.failedUpdates(manager: pluginSourceManager)
            if !TVPluginStatus.failedInstalls(manager: pluginSourceManager).isEmpty {
                retryFailedInstalls()
            } else if !failedUpdates.isEmpty {
                updatePlugins(failedUpdates)
            } else {
                checkUpdates()
            }
        case .updates: updateSummaryAll()
        case .unchecked, .current: checkUpdates()
        case .checking: break
        }
    }

    private func updateSummaryAll() {
        updatePlugins(installedIDs.filter { pluginSourceManager.hasUpdate(for: $0) })
    }

    private func stopOperation() {
        consentService.cancelOperations()
        let ids = pluginSourceManager.installBatch.pluginIds + pluginSourceManager.updateBatch.pluginIds
        for id in ids { pluginSourceManager.cancelInstallation(pluginId: id) }
    }

    private func checkUpdates() {
        guard !pluginSourceManager.isManagementBusy else { return }
        pluginSourceManager.updateBatch.clearResult()
        startOperation { await reloadCatalog() }
    }

    private func performPluginAction(_ id: String) {
        guard !consentService.isPresenting else { return }
        if pluginSourceManager.isPendingInstallation(for: id) {
            pluginSourceManager.cancelInstallation(pluginId: id)
            return
        }
        guard !pluginSourceManager.isManagementBusy else { return }
        if pluginSourceManager.installedVersion(for: id) != nil {
            if pluginSourceManager.hasUpdate(for: id) { updatePlugins([id]) }
        } else if case .failed = TVPluginStatus.phase(id, manager: pluginSourceManager) {
            installPlugin(id)
        } else {
            openPlugin(id)
        }
    }

    private func installPlugin(_ id: String) {
        guard !pluginSourceManager.isManagementBusy else { return }
        startOperation {
            _ = await pluginSourceManager.installPlugins(pluginIds: [id])
            await refreshAfterMutation()
        }
    }

    private func installAllAvailable() {
        let ids = installableIDs
        guard !ids.isEmpty, !pluginSourceManager.isManagementBusy else { return }
        startOperation {
            _ = await pluginSourceManager.installPlugins(pluginIds: ids, confirmLoginIndividually: true)
            await refreshAfterMutation()
        }
    }

    private func retryFailedInstalls() {
        let ids = TVPluginStatus.failedInstalls(manager: pluginSourceManager)
        guard !ids.isEmpty, !pluginSourceManager.isManagementBusy else { return }
        startOperation {
            _ = await pluginSourceManager.installPlugins(pluginIds: ids, confirmLoginIndividually: true)
            await refreshAfterMutation()
        }
    }

    private func updatePlugins(_ ids: [String]) {
        guard !ids.isEmpty, !pluginSourceManager.isManagementBusy else { return }
        startOperation {
            _ = await pluginSourceManager.updateAllPlugins(pluginIds: ids)
            await refreshAfterMutation()
        }
    }

    private func startOperation(_ action: @escaping @MainActor () async -> Void) {
        guard !operationInProgress else { return }
        operationInProgress = true
        consentService.startOperation {
            defer { operationInProgress = false }
            await commitUninstall()
            guard !Task.isCancelled else { return }
            await action()
        }
    }

    private func reloadCatalog(force: Bool = true) async {
        guard !pluginSourceManager.isManagementBusy else { return }
        await pluginSourceManager.fetchAllSourceIndexes(force: force)
        guard !Task.isCancelled else { return }
        hasChecked = !pluginSourceManager.sourceURLs.isEmpty &&
            TVPluginStatus.sourceFailures(manager: pluginSourceManager).isEmpty
        rebuildCatalog()
    }

    private func refreshAfterMutation() async {
        #if DEBUG
        if audit != nil {
            rebuildCatalog()
            return
        }
        #endif
        await PluginAppGroupSync.syncToAppGroupAsync()
        await pluginAvailability.refresh()
        await pluginSourceManager.refreshCatalogFromLoadedSources()
        rebuildCatalog()
    }

    private func refreshAfterSourceAdded() async {
        await pluginSourceManager.refreshCatalogFromLoadedSources(displaysAllSources: true)
        rebuildCatalog()
        if showAddSource, !availableIDs.isEmpty { focusToRestore = catalogFocus }
    }

    private func runAutoAction(_ action: PluginManagementAutoAction) async {
        switch action {
        case .oneClickInstall:
            await appViewModel.pluginSourceSyncService.performOneClickInstall(
                pluginSourceManager: pluginSourceManager, pluginAvailability: pluginAvailability,
                consentRequester: consentService)
        case .installFromDeepLink(let input):
            let sourceName: String
            if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https", let host = url.host(), !host.isEmpty {
                sourceName = host
            } else {
                sourceName = "订阅口令"
            }
            let approved = await consentService.requestConsent(reason: .addingSubscriptionSource(url: sourceName))
            guard !Task.isCancelled else { return }
            guard approved else {
                // A deep link can open management before its first catalog fetch.
                if pluginSourceManager.remotePlugins.isEmpty && !pluginSourceManager.sourceURLs.isEmpty {
                    await reloadCatalog()
                }
                return
            }
            let added = await pluginSourceManager.addSourceFromInput(input)
            guard !Task.isCancelled, !added.isEmpty else { return }
            await pluginSourceManager.fetchAllSourceIndexes()
            guard !Task.isCancelled else { return }
            let ids = pluginSourceManager.catalogPlugins(forSourceURLs: added)
                .filter { pluginSourceManager.installedVersion(for: $0.id) == nil }
                .map(\.id)
            _ = await pluginSourceManager.installPlugins(pluginIds: ids, sourceURLs: added)
        }
        await refreshAfterMutation()
    }
}
