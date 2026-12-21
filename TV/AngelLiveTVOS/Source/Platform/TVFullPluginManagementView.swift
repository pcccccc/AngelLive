import SwiftUI
import UIKit
import Combine
import AngelLiveCore
import AngelLiveDependencies

/// FullUI keeps the catalog, source drawer and reversible uninstall in one focus hierarchy.
struct TVFullPluginManagementView: View {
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
    @State private var selectedPlugin: TVFullPluginSelection?
    @State private var showSources = false
    @State private var returnToSourcesWhenIdle = false
    @State private var showAddSource = false
    @State private var loadedCatalog = false
    @State private var operationInProgress = false
    @State private var focusToRestore: TVFullPluginFocus = .summary
    @State private var lastManagementFocus: TVFullPluginFocus = .summary
    @FocusState private var focusedAction: TVFullPluginFocus?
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
            .background { TVFullUICanvasBackground() }
            .preferredColorScheme(.dark)
            .overlay {
                if showsConsent {
                    TVPluginConsentSurface(consent: consentService, stopBatch: stopBatchAction)
                        .id(pluginSourceManager.installBatch.currentPluginId)
                }
            }
            .interactiveDismissDisabled()
            .tvFullUIBackCommand(enabled: managementIsVisible) {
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
                withAnimation(TVFullUIMotion.shelfGraduation(reduceMotion: reduceMotion)) {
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
                TVFullPluginDetailView(pluginID: selection.id, manager: pluginSourceManager,
                    availability: pluginAvailability,
                    performAction: performPluginAction, install: installPlugin, uninstall: stageUninstall,
                    onClose: { selectedPlugin = nil })
                    .environment(appViewModel)
                    .environment(consentService)
            }
            .fullScreenCover(isPresented: $showAddSource, onDismiss: { restoreManagementFocus(focusToRestore) }) {
                TVFullPluginSourceInputView(onAdded: refreshAfterSourceAdded)
                    .environment(appViewModel)
            }
            .onDisappear {
                if managementIsVisible {
                    consentService.endFullUIPresentation()
                    flushUninstall()
                }
            }
            .background {
                TVFullPluginConsentLifetime(consent: consentService)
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
        let initialFocus: TVFullPluginFocus = isEmpty ? .addSource : (personalOnly ? .sources : catalogFocus)
        let blocked = showSources || showsConsent
        return GeometryReader { geometry in
            ZStack {
                ZStack(alignment: .bottom) {
                    catalog(host: host, isEmpty: isEmpty)
                    undoNotice
                }
                .defaultFocus($focusedAction, initialFocus)
                .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion),
                           value: deferredUninstall.pendingUninstallDeadline)
                .disabled(blocked)
                .allowsHitTesting(!blocked)
                .accessibilityHidden(blocked)

                if showSources {
                    TVFullUISurface.drawerScrim
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if showSources {
                        TVFullPluginSourcesDrawer(manager: pluginSourceManager, isPreview: host == nil,
                            onClose: closeSources, refreshAll: { startOperation(reloadCatalog) },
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
                .padding(.bottom, TVFullUILayout.verticalSafeArea)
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
                    .font(TVFullUIType.badge)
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
                .font(TVFullUIType.badge)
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
                ProgressView("正在读取来源").font(TVFullUIType.body)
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

    private var catalogFocus: TVFullPluginFocus {
        if let id = availableIDs.first {
            return TVPluginStatus.canFocusInstallAll(manager: pluginSourceManager, count: installableIDs.count)
                ? .installAll : .available(id)
        }
        return installedIDs.first.map(TVFullPluginFocus.installed) ?? .summary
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

    private var installSuccesses: Set<String> {
        Set(pluginSourceManager.installBatch.outcomes.compactMap { $0.value == .installed ? $0.key : nil })
    }

    private var updateSuccesses: Set<String> {
        Set(pluginSourceManager.updateBatch.outcomes.compactMap { $0.value == .updated ? $0.key : nil })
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
        selectedPlugin = TVFullPluginSelection(id: id)
    }

    private func restoreManagementFocus(_ target: TVFullPluginFocus) {
        guard managementIsVisible, !consentService.isPresenting else { return }
        let destination: TVFullPluginFocus
        switch target {
        case .installed(let id) where !installedIDs.contains(id):
            destination = availableIDs.contains(id) ? .available(id) : catalogFocus
        case .available(let id) where installedIDs.contains(id): destination = .installed(id)
        case .available(let id) where !availableIDs.contains(id): destination = catalogFocus
        case .installAll where !TVPluginStatus.canFocusInstallAll(manager: pluginSourceManager, count: installableIDs.count):
            destination = installableIDs.first.map(TVFullPluginFocus.available) ?? catalogFocus
        case .undo where deferredUninstall.pendingUninstallDeadline == nil: destination = catalogFocus
        default: destination = target
        }
        if focusedAction != destination { focusedAction = destination }
    }

    private func openSources() {
        guard !operationInProgress, !pluginSourceManager.isManagementBusy, !consentService.isPresenting else { return }
        flushUninstall()
        withAnimation(TVFullUIMotion.drawerPresent(reduceMotion: reduceMotion)) { showSources = true }
    }

    private func closeSources() {
        withAnimation(TVFullUIMotion.drawerDismiss(reduceMotion: reduceMotion)) { showSources = false }
    }

    private func openAddSource() {
        guard !operationInProgress, !pluginSourceManager.isManagementBusy, !consentService.isPresenting else { return }
        flushUninstall()
        focusToRestore = .addSource
        showAddSource = true
    }

    private func closeManagement() {
        loadedCatalog = false
        consentService.endFullUIPresentation()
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
            focusToRestore = neighbor.map(TVFullPluginFocus.installed) ?? .summary
            withAnimation(TVFullUIMotion.shelfGraduation(reduceMotion: reduceMotion)) { rebuildCatalog() }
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
        withAnimation(TVFullUIMotion.shelfGraduation(reduceMotion: reduceMotion)) { rebuildCatalog() }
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
        consentService.cancelFullUIOperations()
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
        consentService.startFullUIOperation {
            defer { operationInProgress = false }
            await commitUninstall()
            guard !Task.isCancelled else { return }
            await action()
        }
    }

    private func reloadCatalog() async {
        guard !pluginSourceManager.isManagementBusy else { return }
        await pluginSourceManager.fetchAllSourceIndexes()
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

private struct TVPluginFocusObserver: ViewModifier {
    let focus: FocusState<TVFullPluginFocus?>.Binding
    let changed: (TVFullPluginFocus?, TVFullPluginFocus?) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: focus.wrappedValue) { previous, next in changed(previous, next) }
    }
}

/// Removing the whole management tree can leave the root already hidden behind a cover.
/// SwiftUI dismantles this view when that tree is removed, even if a download still retains its state.
private struct TVFullPluginConsentLifetime: UIViewRepresentable {
    let consent: PluginInstallConsentService

    func makeCoordinator() -> PluginInstallConsentService { consent }
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: PluginInstallConsentService) {
        coordinator.endFullUIPresentation()
    }
}

struct TVFullPluginSelection: Identifiable {
    let id: String
}

enum TVFullPluginFocus: Hashable {
    case summary, sources, addSource, installAll, undo
    case installed(String), available(String)
    case detailAction, detailLogin, detailUninstall, detailInformation
    case source(String), playlist(UUID), playlistName, playlistIcon, playlistURL
    case directStream(String), streamTitle, streamURL, saveOnly
    case sourceAdd, sourceRefresh, sourceDelete, sourceDeleteAll, sourceBack, sourceEdit
    case inputMode(UnifiedSourceInputMode), inputField, inputAdd, inputCancel
}

private struct TVFullPluginDetailView: View {
    let pluginID: String
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let performAction: (String) -> Void
    let install: (String) -> Void
    let uninstall: (String) -> Void
    let onClose: () -> Void

    @Environment(AppState.self) private var appViewModel
    @Environment(PluginInstallConsentService.self) private var consent
    @ObservedObject private var credentials = PlatformCredentialSyncService.shared
    @FocusState private var focus: TVFullPluginFocus?
    @State private var showLogin = false
    @ScaledMetric(relativeTo: .title) private var nameSize: CGFloat = 36

    private var remote: RemotePluginDisplayItem? {
        manager.latestDisplayItem(for: pluginID) ?? manager.remotePlugins.first { $0.id == pluginID }
    }
    private var installed: Bool { manager.installedVersion(for: pluginID) != nil }
    private var needsLogin: Bool { availability.requiresLogin(for: pluginID, remote: remote) }
    private var phase: PluginManagementRowPhase { TVPluginStatus.phase(pluginID, manager: manager) }
    private var hasInlineConsent: Bool {
        consent.isPresenting && manager.installBatch.pluginIds == [pluginID] &&
            consent.pendingReason?.isLoginRequest(for: pluginID) == true
    }

    private var canLogin: Bool {
        installed && needsLogin && !credentials.isLoggedIn(pluginId: pluginID)
    }

    private var preferredFocus: TVFullPluginFocus {
        if !installed || manager.isPendingInstallation(for: pluginID) || (phase != .idle && phase != .success) {
            return .detailAction
        }
        return canLogin ? .detailLogin : .detailInformation
    }

    var body: some View {
        let showsConsentSurface = consent.isPresenting && !hasInlineConsent
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 0) {
                identity
                Spacer(minLength: 24)
                actions
            }
            .padding(32)
            .frame(maxWidth: 460, maxHeight: .infinity, alignment: .topLeading)
            .tvInnerGroupSurface(cornerRadius: 28)
            .focusSection()

            TVPluginDetailInformation(pluginID: pluginID, manager: manager, availability: availability,
                focus: $focus)
                .frame(maxWidth: 940, maxHeight: .infinity)
        }
        .frame(maxWidth: 1440, maxHeight: 860)
        .padding(.horizontal, TVPluginLayout.pageMargin)
        .padding(.top, 120)
        .padding(.bottom, 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background { TVFullUICanvasBackground() }
        .preferredColorScheme(.dark)
        .defaultFocus($focus, preferredFocus)
        .onAppear {
            if !consent.isPresenting { focus = preferredFocus }
        }
        .disabled(showsConsentSurface)
        .accessibilityHidden(showsConsentSurface)
        .overlay {
            if showsConsentSurface { TVPluginConsentSurface(consent: consent) }
        }
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(enabled: !showLogin, perform: close)
        .onChange(of: preferredFocus) { previous, target in
            if !showLogin, focus == previous || focus == nil { focus = target }
        }
        .onChange(of: consent.isPresenting) { _, presenting in
            if !presenting || hasInlineConsent { focus = preferredFocus }
        }
        .onDisappear {
            if !showLogin && consent.isPresenting { consent.resolve(false) }
        }
        .fullScreenCover(isPresented: $showLogin, onDismiss: { focus = preferredFocus }) {
            AccountManagementView(recoveryPluginIDs: [pluginID])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TVFullUICanvasBackground() }
                .environment(appViewModel)
        }
    }

    private var identity: some View {
        let name = manager.managementDisplayName(for: pluginID)
        let item = remote?.item
        let version = manager.installedVersion(for: pluginID) ?? item?.version
        return VStack(alignment: .leading, spacing: 18) {
            TVPluginManagementIcon(pluginID: pluginID, name: name, remote: item,
                size: TVPluginLayout.detailIcon, revision: availability.catalogRevision)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityHidden(true)
            Text(name)
                .font(.system(size: nameSize, weight: .bold))
                .lineLimit(3).minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Circle()
                    .fill(installed ? TVPluginLayout.success : TVFullUISurface.brandCoral)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(installed ? "已安装" : "可安装").fixedSize()
                if let version, !version.isEmpty {
                    Text("· \(TVPluginLayout.versionText(version))")
                        .monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
            }
            .font(TVFullUIType.cardMeta)
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 10) {
                if let host = sourceHost {
                    Text("来自 \(host)").lineLimit(2).truncationMode(.middle)
                }
                if needsLogin {
                    Text(credentials.isLoggedIn(pluginId: pluginID) ? "已登录" : "需要登录")
                }
                if manager.hasUpdate(for: pluginID), let latest = manager.latestVersion(for: pluginID) {
                    Text("可更新至 \(TVPluginLayout.versionText(latest))")
                        .monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
            }
            .font(TVFullUIType.cardMeta)
            .foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourceHost: String? {
        let source = manager.latestSourceURL(for: pluginID) ?? manager.sourceURLs.first { url in
            manager.catalogPlugins(forSourceURLs: [url]).contains { $0.id == pluginID }
        }
        return source.flatMap { URL(string: $0)?.host() }
    }

    private var actions: some View {
        let activity = consent.isPresenting ? nil : TVPluginInstallationActivity(phase: phase, manager: manager, pluginID: pluginID)
        let canStop = manager.isPendingInstallation(for: pluginID)
        return VStack(spacing: 14) {
            if preferredFocus == .detailAction {
                TVPluginConfirmRow(title: activity.map { canStop ? "\($0.title) · 停止" : $0.title } ?? primaryTitle,
                    symbol: primarySymbol, installation: activity, showsInstallationStop: canStop,
                    action: primaryAction)
                    .focused($focus, equals: .detailAction)
                    .accessibilityIdentifier("plugins.detail.primary")
            }
            if canLogin {
                TVPluginConfirmRow(title: "账号登录", symbol: "person.crop.circle") {
                    showLogin = true
                }
                .focused($focus, equals: .detailLogin)
            }
            if hasInlineConsent {
                TVPluginConfirmRow(title: "取消安装", symbol: "xmark", action: close)
            }
            if installed {
                TVPluginConfirmRow(title: "卸载插件", symbol: "trash", confirmation: "再按一次卸载",
                    destructive: true, disabled: manager.isManagementBusy,
                    action: { uninstall(pluginID) })
                    .focused($focus, equals: .detailUninstall)
                    .accessibilityIdentifier("plugins.detail.uninstall")
            }
        }
    }

    private var primaryTitle: String {
        if hasInlineConsent { return "需要登录 · 继续安装" }
        switch phase {
        case .install: return "安装插件"
        case .update: return "更新插件"
        case .queued, .progress: return "停止"
        case .failed: return "重试"
        case .success, .idle: return "已安装"
        }
    }

    private var primarySymbol: String {
        switch phase {
        case .failed: "arrow.clockwise"
        case .success, .idle: "checkmark"
        default: "arrow.down.circle"
        }
    }

    private func primaryAction() {
        if hasInlineConsent { consent.resolve(true); return }
        guard !consent.isPresenting else { return }
        if manager.isPendingInstallation(for: pluginID) {
            manager.cancelInstallation(pluginId: pluginID)
            return
        }
        guard !manager.isManagementBusy else { return }
        switch phase {
        case .update: performAction(pluginID)
        case .install where remote != nil: install(pluginID)
        case .failed:
            if installed { performAction(pluginID) }
            else if remote != nil { install(pluginID) }
        default: break
        }
    }

    private func close() {
        if consent.isPresenting {
            consent.resolve(false)
            focus = .detailAction
            return
        }
        onClose()
    }
}

private struct TVPluginDetailInformation: View {
    let pluginID: String
    let manager: PluginSourceManager
    let availability: PluginAvailabilityService
    let focus: FocusState<TVFullPluginFocus?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var headingSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 26
    @State private var manifest: LiveParsePluginManifest?
    @State private var features: [PlatformFeature] = []
    @State private var viewportHeight: CGFloat = 0
    @State private var contentFrame: CGRect = .zero

    private let bottomMargin: CGFloat = 36

    var body: some View {
        let isFocused = focus.wrappedValue == .detailInformation
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        VStack(alignment: .leading, spacing: 24) {
            Text("更新日志与说明")
                .font(.system(size: headingSize, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            ScrollViewReader { proxy in
                ScrollView {
                    information
                        .onGeometryChange(for: CGRect.self) { geometry in
                            geometry.frame(in: .scrollView(axis: .vertical))
                        } action: { contentFrame = $0 }
                        .id(pluginID)
                }
                .contentMargins(.bottom, bottomMargin, for: .scrollContent)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
                .mask {
                    VStack(spacing: 0) {
                        Color.white
                        LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 28)
                    }
                }
                .focusable()
                .focused(focus, equals: .detailInformation)
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    guard direction == .up || direction == .down else { return }
                    scrollText(direction, with: proxy)
                }
                .accessibilityIdentifier("plugins.detail.information")
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TVFullUISurface.cardFill, in: shape)
        .overlay {
            shape.strokeBorder(isFocused ? Color.white.opacity(0.32) : TVFullUISurface.cardBorder,
                lineWidth: isFocused ? 1.5 : 0.5)
                .allowsHitTesting(false)
        }
        .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        .focusSection()
        .task(id: [pluginID, String(availability.catalogRevision)]) {
            let result = await Self.loadInformation(for: pluginID)
            guard !Task.isCancelled else { return }
            manifest = result.manifest
            features = result.features
        }
    }

    @concurrent
    nonisolated private static func loadInformation(
        for pluginID: String
    ) async -> (manifest: LiveParsePluginManifest?, features: [PlatformFeature]) {
        let manifest = try? LiveParsePlugins.shared.resolveManifest(pluginId: pluginID).manifest
        let features = PlatformCapability.declaredFeatures(forPluginId: pluginID) ?? []
        return (manifest, features)
    }

    // A single paragraph can exceed the viewport. Page through the full text without moving focus.
    private func scrollText(_ direction: MoveCommandDirection, with proxy: ScrollViewProxy) {
        let visibleHeight = viewportHeight - bottomMargin
        let distance = contentFrame.height - visibleHeight
        guard visibleHeight > 0, distance > 0 else { return }
        let step = visibleHeight * 0.8 * (direction == .down ? 1 : -1)
        let fraction = min(1, max(0, (step - contentFrame.minY) / distance))
        withAnimation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion)) {
            proxy.scrollTo(pluginID, anchor: UnitPoint(x: 0.5, y: fraction))
        }
    }

    private var information: some View {
        let remote = manager.latestDisplayItem(for: pluginID) ?? manager.remotePlugins.first { $0.id == pluginID }
        let item = remote?.item
        let description = (item?.platformDescription ?? manifest?.platformDescription ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let changes = (item?.changelog ?? manifest?.changelog ?? []).filter { !$0.isEmpty }
        let release = item?.changelog != nil ? item?.version : manifest?.version
        return VStack(alignment: .leading, spacing: 24) {
            if case .failed(let reason) = TVPluginStatus.phase(pluginID, manager: manager) {
                Text("操作失败 · \(TVPluginStatus.failureReason(reason))").foregroundStyle(TVPluginLayout.failure)
            }
            if !description.isEmpty {
                Text(description)
            }
            if !features.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("支持的功能").font(TVFullUIType.panelSection)
                    Text(features.map(\.displayName).joined(separator: "、"))
                }
            }
            if !changes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("更新日志" + (release.map { " · \(TVPluginLayout.versionText($0))" } ?? ""))
                        .font(TVFullUIType.panelSection)
                    Text(changes.map { "• \($0)" }.joined(separator: "\n"))
                }
            }
            if description.isEmpty && features.isEmpty && changes.isEmpty {
                Text("暂无更新日志或说明").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: bodySize, weight: .regular))
        .lineSpacing(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The native text view remains the single scroll owner for long consent messages.
struct TVPluginTextReader: UIViewRepresentable {
    enum Paragraph: Equatable {
        case title(String), heading(String), metadata(String), body(String)
    }

    let paragraphs: [Paragraph]
    @Environment(\.isEnabled) private var isEnabled

    final class Reader: UITextView {
        var paragraphs: [Paragraph] = []
        var readerTextSize: DynamicTypeSize?
        override var canBecomeFocused: Bool { isUserInteractionEnabled }
    }

    func makeUIView(context: Context) -> Reader {
        let view = Reader()
        view.backgroundColor = .clear
        view.isSelectable = true
        view.isScrollEnabled = true
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        return view
    }

    func updateUIView(_ view: Reader, context: Context) {
        view.isUserInteractionEnabled = isEnabled
        let textSize = context.environment.dynamicTypeSize
        guard view.paragraphs != paragraphs || view.readerTextSize != textSize else { return }
        view.paragraphs = paragraphs
        view.readerTextSize = textSize
        let result = NSMutableAttributedString()
        for paragraph in paragraphs {
            let (text, font, color): (String, UIFont, UIColor) = switch paragraph {
            case .title(let text): (text, .systemFont(ofSize: 38, weight: .bold), .label)
            case .heading(let text): (text, .systemFont(ofSize: 26, weight: .semibold), .label)
            case .metadata(let text): (text, .monospacedDigitSystemFont(ofSize: 23, weight: .medium), .secondaryLabel)
            case .body(let text): (text, .systemFont(ofSize: 29), .label)
            }
            let scaled = UIFontMetrics.default.scaledFont(for: font)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = scaled.pointSize * 1.45
            style.paragraphSpacing = TVPluginLayout.infoSpacing
            result.append(NSAttributedString(string: (result.length > 0 ? "\n" : "") + text,
                attributes: [.font: scaled, .foregroundColor: color, .paragraphStyle: style]))
        }
        view.attributedText = result
    }
}

private struct TVFullPluginSourcesDrawer: View {
    let manager: PluginSourceManager
    let isPreview: Bool
    let onClose: () -> Void
    let refreshAll: () -> Void
    let refreshCatalog: @MainActor () async -> Void
    let refreshAfterMutation: @MainActor () async -> Void
    let commitUninstall: @MainActor () async -> Void

    @Environment(AppState.self) private var appViewModel
    @State private var selectedSource: TVFullSourceSelection?
    @State private var selectedPlaylist: PlaylistInstance?
    @State private var selectedStream: StreamBookmark?
    @State private var showAddSource = false
    @State private var playlists: [PlaylistInstance] = []
    @Namespace private var focusScope
    @FocusState private var focus: TVFullPluginFocus?
    @State private var savedFocus: TVFullPluginFocus?
    private let rowFocusInset: CGFloat = 12

    private var bookmarks: [StreamBookmark] {
        isPreview ? [] : appViewModel.bookmarkService.bookmarks
    }

    private var drawerIsVisible: Bool {
        selectedSource == nil && selectedPlaylist == nil && selectedStream == nil && !showAddSource
    }

    private var initialFocus: TVFullPluginFocus {
        if isPreview { return .sourceBack }
        if let url = manager.sourceURLs.first { return .source(url) }
        if let playlist = playlists.first { return .playlist(playlist.id) }
        if let stream = bookmarks.first { return .directStream(stream.id) }
        return manager.isManagementBusy ? .sourceBack : .sourceAdd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    group("订阅源") {
                        if manager.sourceURLs.isEmpty { emptyGroup("尚未添加订阅源") }
                        ForEach(manager.sourceURLs, id: \.self) { url in
                            sourceRow(url)
                        }
                    }
                    group("播放列表") {
                        if playlists.isEmpty { emptyGroup("尚未添加播放列表") }
                        ForEach(playlists) { instance in
                            playlistRow(instance)
                        }
                    }
                    group(DirectStreamPlatformIdentity.displayName) {
                        if !isPreview {
                            TVSourceFormError(message: appViewModel.bookmarkService.syncError)
                        }
                        if bookmarks.isEmpty { emptyGroup("尚未添加直链") }
                        ForEach(bookmarks) { stream in
                            streamRow(stream)
                        }
                    }
                }
                .padding(.horizontal, rowFocusInset)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .clipped()
            .padding(.horizontal, -rowFocusInset)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvStaticPanelSurface(cornerRadius: 28)
        .focusScope(focusScope)
        .defaultFocus($focus, initialFocus)
        .tvFullUIBackCommand(enabled: drawerIsVisible, perform: onClose)
        .onAppear {
            reloadPlaylists()
            restoreFocus()
        }
        .onChange(of: manager.sourceURLs) { recoverRemovedFocus() }
        .onChange(of: bookmarks.map(\.id)) { recoverRemovedFocus() }
        .onReceive(
            NotificationCenter.default.publisher(for: .playlistInstancesDidChange).receive(on: RunLoop.main)
        ) { _ in
            reloadPlaylists()
            recoverRemovedFocus()
        }
        .fullScreenCover(item: $selectedSource, onDismiss: restoreFocus) { selection in
            TVFullSourceDetailView(sourceURL: selection.id, manager: manager,
                refreshAfterMutation: refreshAfterMutation, commitUninstall: commitUninstall,
                onClose: { if selectedSource?.id == selection.id { selectedSource = nil } })
        }
        .fullScreenCover(item: $selectedPlaylist, onDismiss: restoreFocus) { instance in
            TVPlaylistDetailView(instance: instance, commitUninstall: commitUninstall,
                onClose: { if selectedPlaylist?.id == instance.id { selectedPlaylist = nil } })
                .environment(appViewModel)
        }
        .fullScreenCover(item: $selectedStream, onDismiss: restoreFocus) { stream in
            TVDirectStreamEditView(bookmark: stream)
                .environment(appViewModel)
        }
        .fullScreenCover(isPresented: $showAddSource, onDismiss: restoreFocus) {
            TVFullPluginSourceInputView(onAdded: refreshCatalog)
                .environment(appViewModel)
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Text("来源")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            control("刷新全部订阅源", symbol: "arrow.clockwise", target: .sourceRefresh, action: refreshAll)
                .disabled(manager.isManagementBusy || manager.sourceURLs.isEmpty)
            control("添加来源", symbol: "plus", target: .sourceAdd) {
                savedFocus = .sourceAdd
                showAddSource = true
            }
            .disabled(isPreview || manager.isManagementBusy)
            control("关闭来源", symbol: "xmark", target: .sourceBack, action: onClose)
        }
        .focusSection()
    }

    private func control(_ title: String, symbol: String, target: TVFullPluginFocus,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(TVFullUIType.panelSection)
                .frame(width: TVFullUILayout.minControlSize, height: TVFullUILayout.minControlSize)
        }
        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: focus == target, shape: .circle))
        .focused($focus, equals: target)
        .accessibilityLabel(title)
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(TVFullUIType.groupHeader)
                .foregroundStyle(TVFullUISurface.groupHeader)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func emptyGroup(_ message: String) -> some View {
        Text(message)
            .font(TVFullUIType.cardMeta)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func sourceRow(_ url: String) -> some View {
        let health = manager.health(for: url)
        let status = sourceStatus(health)
        if isPreview {
            rowLabel(title: "示例订阅源", status: status, address: "本地示例目录",
                failed: health.isFailed, isFocused: false)
                .tvFullUIRowSurface(isFocused: false, cornerRadius: 18)
                .accessibilityElement(children: .combine)
        } else {
            Button {
                openSource(url)
            } label: {
                rowLabel(title: URL(string: url)?.host() ?? "订阅源", status: status,
                    address: abbreviatedURL(url), failed: health.isFailed, isFocused: focus == .source(url))
            }
            .buttonStyle(TVPluginButtonStyle())
            .focusEffectDisabled()
            .focused($focus, equals: .source(url))
            .contextMenu {
                Button("刷新", systemImage: "arrow.clockwise") {
                    Task { _ = await manager.refreshSource(url) }
                }
                .disabled(manager.isManagementBusy || health == .checking)
                Button("查看详情", systemImage: "info.circle") { openSource(url) }
            }
            .accessibilityHint("查看订阅源详情")
        }
    }

    private func playlistRow(_ instance: PlaylistInstance) -> some View {
        Button {
            savedFocus = .playlist(instance.id)
            selectedPlaylist = instance
        } label: {
            rowLabel(title: instance.name, status: "M3U", address: abbreviatedURL(instance.sourceURL),
                failed: false, isFocused: focus == .playlist(instance.id))
        }
        .buttonStyle(TVPluginButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .playlist(instance.id))
        .accessibilityHint("查看播放列表详情")
    }

    private func streamRow(_ bookmark: StreamBookmark) -> some View {
        Button {
            savedFocus = .directStream(bookmark.id)
            selectedStream = bookmark
        } label: {
            rowLabel(title: bookmark.title, status: "直链", address: abbreviatedURL(bookmark.url),
                failed: false, isFocused: focus == .directStream(bookmark.id))
        }
        .buttonStyle(TVPluginButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .directStream(bookmark.id))
        .accessibilityHint("编辑或删除直链")
    }

    private func rowLabel(title: String, status: String, address: String,
                          failed: Bool, isFocused: Bool) -> some View {
        let muted = isFocused ? TVFullUISurface.focusForeground.opacity(0.68) : .white.opacity(0.68)
        let failure = isFocused ? TVPluginStatusColor.focusedFailure : TVPluginStatusColor.failure
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(TVFullUIType.cardTitle)
                .truncationMode(.middle)
            HStack(spacing: 0) {
                Text(status)
                    .foregroundStyle(failed ? failure : muted)
                    .layoutPriority(1)
                Text(verbatim: " · \(address)")
                    .foregroundStyle(muted)
                    .truncationMode(.middle)
            }
            .font(TVFullUIType.cardMeta)
            .monospacedDigit()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func openSource(_ url: String) {
        savedFocus = .source(url)
        selectedSource = TVFullSourceSelection(id: url)
    }

    private func reloadPlaylists() {
        guard !isPreview else { return }
        playlists = PlaylistInstanceStore.shared.all()
    }

    private var savedRowWasRemoved: Bool {
        switch savedFocus {
        case .source(let url): !manager.sourceURLs.contains(url)
        case .playlist(let id): !playlists.contains(where: { $0.id == id })
        case .directStream(let id): !bookmarks.contains(where: { $0.id == id })
        default: false
        }
    }

    private func recoverRemovedFocus() {
        // Back can return to the drawer before a confirmed removal finishes.
        guard drawerIsVisible, savedRowWasRemoved, focus == nil || focus == savedFocus else { return }
        restoreFocus()
    }

    private func restoreFocus() {
        if savedRowWasRemoved { savedFocus = nil }
        focus = savedFocus ?? initialFocus
    }

    private func sourceStatus(_ health: PluginSourceHealth) -> String {
        switch health {
        case .unknown: "未检查"
        case .checking: "检查中"
        case .healthy(let count): "\(count) 个插件"
        case .failed: "读取失败"
        }
    }
}

// Credentials may be embedded in the user info, path, query or fragment.
private func abbreviatedURL(_ value: String) -> String {
    guard let url = URL(string: value), let scheme = url.scheme, let host = url.host(), !host.isEmpty else {
        return "地址已隐藏"
    }
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host)\(port)/…"
}

private struct TVFullSourceSelection: Identifiable { let id: String }

private struct TVFullSourceDetailView: View {
    let sourceURL: String
    let manager: PluginSourceManager
    let refreshAfterMutation: @MainActor () async -> Void
    let commitUninstall: @MainActor () async -> Void
    let onClose: () -> Void
    @FocusState private var focus: TVFullPluginFocus?
    @State private var isRefreshing = false
    @State private var isRemoving = false
    var body: some View {
        TVFullDualColumnLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.infoSpacing) {
                Image(systemName: "link").font(.system(size: 72)).foregroundStyle(.secondary)
                Text(URL(string: sourceURL)?.host() ?? "订阅源").font(TVFullUIType.panelTitle).lineLimit(1)
                Text(verbatim: abbreviatedURL(sourceURL)).font(TVFullUIType.body).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).tvReadableCopy()
                if case .failed(let reason) = manager.health(for: sourceURL) {
                    Text(TVPluginStatus.failureReason(reason)).font(TVFullUIType.body)
                        .foregroundStyle(TVPluginLayout.failure).tvReadableCopy()
                }
                Text("删除来源时可保留插件，或同时卸载仅由此来源提供的插件。")
                    .font(TVFullUIType.body).foregroundStyle(.secondary).tvReadableCopy()
            }
        } right: {
            VStack(spacing: TVPluginLayout.actionSpacing) {
                TVFullOperationRow(title: isRefreshing ? "刷新中" : "刷新订阅源", symbol: "arrow.clockwise",
                    disabled: manager.isManagementBusy || isRefreshing || isRemoving) {
                        isRefreshing = true
                        Task {
                            _ = await manager.refreshSource(sourceURL)
                            await refreshAfterMutation()
                            isRefreshing = false
                        }
                    }.focused($focus, equals: .sourceRefresh)
                TVFullOperationRow(title: "返回", symbol: "chevron.left", action: onClose)
                    .focused($focus, equals: .sourceBack)
                TVPluginConfirmRow(title: "删除来源 · 保留插件", symbol: "trash",
                    confirmation: "再按一次删除来源", destructive: true,
                    disabled: manager.isManagementBusy || isRefreshing || isRemoving) {
                        removeSource(includingPlugins: false)
                    }
                    .focused($focus, equals: .sourceDelete)
                    .padding(.top, TVPluginLayout.destructiveSpacing)
                TVPluginConfirmRow(title: "删除并卸载关联插件", symbol: "trash",
                    confirmation: "再按一次删除并卸载", destructive: true,
                    disabled: manager.isManagementBusy || isRefreshing || isRemoving) {
                        removeSource(includingPlugins: true)
                    }.focused($focus, equals: .sourceDeleteAll)
            }.focusSection()
        }
        .defaultFocus($focus, .sourceRefresh)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(perform: onClose)
    }

    private func removeSource(includingPlugins: Bool) {
        guard !isRemoving else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            await commitUninstall()
            if includingPlugins {
                await manager.removeSourceAndAssociatedPlugins(sourceURL)
                await refreshAfterMutation()
            } else {
                manager.removeSource(sourceURL)
            }
            onClose()
        }
    }
}

private struct TVPlaylistDetailView: View {
    let instance: PlaylistInstance
    let commitUninstall: @MainActor () async -> Void
    let onClose: () -> Void
    @Environment(AppState.self) private var appViewModel
    @State private var status: PlaylistRefreshStatus?
    @State private var isRefreshing = false
    @State private var isRemoving = false
    @State private var isEditing = false
    @State private var message: String?
    @FocusState private var focus: TVFullPluginFocus?

    var body: some View {
        TVFullDualColumnLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.infoSpacing) {
                Image(systemName: "list.and.film").font(.system(size: 72)).foregroundStyle(.secondary)
                Text(instance.name).font(TVFullUIType.panelTitle).lineLimit(1)
                Text(verbatim: abbreviatedURL(instance.sourceURL)).font(TVFullUIType.body).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).tvReadableCopy()
                if let count = status?.channelCount {
                    Text("\(count) 个频道").font(TVFullUIType.body).foregroundStyle(.secondary).monospacedDigit()
                }
                if let error = message ?? status?.lastErrorMessage {
                    Text(TVPluginStatus.failureReason(error)).font(TVFullUIType.body)
                        .foregroundStyle(TVPluginLayout.failure).tvReadableCopy()
                }
            }
        } right: {
            VStack(spacing: TVPluginLayout.actionSpacing) {
                TVFullOperationRow(title: isRefreshing ? "正在刷新" : "刷新播放列表", symbol: "arrow.clockwise",
                    disabled: isRefreshing || isRemoving, action: refresh)
                    .focused($focus, equals: .sourceRefresh)
                TVFullOperationRow(title: "编辑播放列表", symbol: "pencil", disabled: isRefreshing || isRemoving) { isEditing = true }
                    .focused($focus, equals: .sourceEdit)
                TVFullOperationRow(title: "返回", symbol: "chevron.left", action: onClose)
                    .focused($focus, equals: .sourceBack)
                TVPluginConfirmRow(title: "删除播放列表", symbol: "trash", confirmation: "再按一次删除",
                    destructive: true, disabled: isRefreshing || isRemoving, action: remove)
                    .focused($focus, equals: .sourceDelete)
                    .padding(.top, TVPluginLayout.destructiveSpacing)
            }.focusSection()
        }
        .defaultFocus($focus, .sourceRefresh)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(enabled: !isEditing, perform: onClose)
        .task { status = await PlaylistPlatformService.shared.status(instanceID: instance.id) }
        .fullScreenCover(isPresented: $isEditing, onDismiss: { focus = .sourceEdit }) {
            TVPlaylistEditView(instance: instance, onSaved: onClose).environment(appViewModel)
        }
    }

    private func refresh() {
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            do {
                _ = try await PlaylistPlatformService.shared.refresh(instanceID: instance.id)
                message = nil
            } catch { message = PlaylistPlatformService.userMessage(for: error) }
            status = await PlaylistPlatformService.shared.status(instanceID: instance.id)
        }
    }

    private func remove() {
        guard !isRemoving else { return }
        isRemoving = true
        Task {
            defer { isRemoving = false }
            await commitUninstall()
            do {
                try await PlaylistInstanceStore.shared.removeAsync(id: instance.id)
                await PlaylistPlatformService.shared.removeCache(instanceID: instance.id)
                onClose()
            } catch { message = PlaylistPlatformService.userMessage(for: error) }
        }
    }
}

private struct TVPluginRemoteInputLayout<Form: View>: View {
    @ViewBuilder let form: () -> Form

    var body: some View {
        HStack(alignment: .center, spacing: 64) {
            GeometryReader { geometry in
                ScrollView {
                    form()
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollClipDisabled()
            }
            TVPluginRemoteInputPanel()
        }
        .frame(maxWidth: 1440)
        .padding(.horizontal, TVPluginLayout.pageMargin)
        .padding(.vertical, TVPluginLayout.topMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .background { TVFullUICanvasBackground() }
        .preferredColorScheme(.dark)
    }
}

private struct TVPluginRemoteInputPanel: View {
    @Environment(AppState.self) private var appViewModel
    @Environment(\.scenePhase) private var scenePhase
    private let side: CGFloat = 304
    private let inset: CGFloat = 28

    var body: some View {
        let service = appViewModel.remoteInputService
        VStack(alignment: .center, spacing: 16) {
            Text("手机扫码输入")
                .font(TVFullUIType.panelSection)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            if service.isRunning && !service.localIPAddress.isEmpty {
                let urlString = "http://\(service.localIPAddress):\(service.port)/config"
                TVRenderedQRCode(payload: urlString, side: side)
                    .accessibilityLabel("扫码用手机输入")
                Text(verbatim: urlString)
                    .font(TVFullUIType.cardMeta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(maxWidth: side, centered: true)
                    .fixedSize(horizontal: false, vertical: true)
            } else if service.isStarting {
                ProgressView("正在启动远程输入…")
                    .font(TVFullUIType.cardMeta)
                    .frame(width: side, height: side)
            } else {
                VStack(spacing: TVPluginLayout.actionSpacing) {
                    Text("暂时无法扫码，请检查网络连接。")
                        .font(TVFullUIType.cardMeta)
                        .foregroundStyle(.secondary)
                        .tvReadableCopy(maxWidth: side, centered: true)
                    Button("重试", action: service.refreshNetworkAddressIfNeeded)
                        .buttonStyle(TVFullUIPillButtonStyle(idleFill: TVFullUISurface.cardFill))
                        .focusEffectDisabled()
                }
                .frame(width: side, height: side)
            }
        }
        .padding(inset)
        .frame(width: side + 2 * inset)
        .tvInnerGroupSurface(cornerRadius: 16 + inset)
        .focusSection()
        .onAppear { service.refreshNetworkAddressIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { service.refreshNetworkAddressIfNeeded() }
        }
    }
}

@concurrent
private func reservedPlaylistNames() async -> Set<String> {
    Set(LiveParseJSPlatformManager.availablePlatforms
        .filter { !PlaylistPlatformIdentity.isPlaylist($0.pluginId) }
        .map(\.displayName))
}

private struct TVPlaylistEditView: View {
    let instance: PlaylistInstance
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appViewModel
    @State private var name: String
    @State private var icon: String
    @State private var source: String
    @State private var remoteName: String?
    @State private var message: String?
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var focus: TVFullPluginFocus?

    init(instance: PlaylistInstance, onSaved: @escaping () -> Void) {
        self.instance = instance
        self.onSaved = onSaved
        _name = State(initialValue: instance.name)
        _icon = State(initialValue: instance.iconURL ?? "")
        _source = State(initialValue: instance.sourceURL)
    }

    var body: some View {
        let isSaving = saveTask != nil
        TVPluginRemoteInputLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
                TVFullPluginSectionHeader(title: "编辑播放列表")
                Group {
                    TextField("名称", text: $name).focused($focus, equals: .playlistName)
                    TextField("播放列表地址", text: $source).focused($focus, equals: .playlistURL)
                    TextField("图标地址（可选）", text: $icon).focused($focus, equals: .playlistIcon)
                }
                .disabled(isSaving)
                TVSourceFormError(message: message)
                TVFullOperationRow(title: isSaving ? "保存中" : "保存", symbol: "checkmark",
                    isLoading: isSaving, isPrimary: true, action: save)
                    .focused($focus, equals: .inputAdd)
                TVFullOperationRow(title: "取消", symbol: "chevron.left", action: cancel)
                    .focused($focus, equals: .inputCancel)
            }.focusSection()
        }
        .defaultFocus($focus, .playlistName)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(perform: cancel)
        .onDisappear { saveTask?.cancel() }
        .onChange(of: appViewModel.remoteInputService.lastEvent?.id) {
            guard saveTask == nil, let event = appViewModel.remoteInputService.lastEvent else { return }
            switch event.field {
            case .title: name = event.value
            case .url: if focus == .playlistIcon { icon = event.value } else { source = event.value }
            case .config:
                if let url = event.url { source = url }
                if let title = event.title, name.isEmpty || name == instance.name || name == remoteName {
                    name = title
                    remoteName = title
                }
            case .search, .cookie: break
            }
        }
    }

    private func cancel() {
        saveTask?.cancel()
        dismiss()
    }

    private func save() {
        guard saveTask == nil else { return }
        message = nil
        saveTask = Task {
            defer { saveTask = nil }
            do {
                let preview = source != instance.sourceURL ? try await PlaylistPlatformService.shared.preview(sourceURL: source) : nil
                let reserved = await reservedPlaylistNames()
                try Task.checkCancellation()
                let updated = try await PlaylistInstanceStore.shared.updateAsync(id: instance.id, name: name,
                    iconURL: icon, sourceURL: source, reservedNames: reserved)
                if let preview { await PlaylistPlatformService.shared.seed(preview, for: updated) }
                if let icon = updated.iconURL, !icon.isEmpty { await PlaylistIconCache.fetch(iconURL: icon) }
                guard !Task.isCancelled else { return }
                dismiss()
                onSaved()
            } catch {
                guard !Task.isCancelled else { return }
                message = PlaylistPlatformService.userMessage(for: error)
            }
        }
    }
}

private struct TVSourceFormError: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(TVFullUIType.cardMeta)
                .foregroundStyle(TVPluginLayout.failure)
                .tvReadableCopy()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct TVDirectStreamEditView: View {
    let bookmark: StreamBookmark
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appViewModel
    @State private var title: String
    @State private var address: String
    @State private var message: String?
    @State private var changeTask: Task<Void, Never>?
    @State private var isRemoving = false
    @FocusState private var focus: TVFullPluginFocus?

    init(bookmark: StreamBookmark) {
        self.bookmark = bookmark
        _title = State(initialValue: bookmark.title)
        _address = State(initialValue: bookmark.url)
    }

    private var isBusy: Bool { changeTask != nil }
    private var isSaving: Bool { isBusy && !isRemoving }
    private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var url: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        TVPluginRemoteInputLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
                TVFullPluginSectionHeader(title: "编辑直链")
                TextField("标题", text: $title)
                    .focused($focus, equals: .streamTitle)
                    .onSubmit { focus = .streamURL }
                    .disabled(isBusy)
                TextField("直链地址", text: $address)
                    .focused($focus, equals: .streamURL)
                    .onSubmit { focus = .inputAdd }
                    .disabled(isBusy)
                TVSourceFormError(message: message)
                TVFullOperationRow(title: isSaving ? "保存中" : "保存", symbol: "checkmark",
                    disabled: isRemoving || name.isEmpty || url.isEmpty, isLoading: isSaving,
                    isPrimary: true, action: save)
                    .focused($focus, equals: .inputAdd)
                TVFullOperationRow(title: isBusy ? "返回" : "取消", symbol: "chevron.left", action: cancel)
                    .focused($focus, equals: .inputCancel)
                TVPluginConfirmRow(title: isRemoving ? "删除中" : "删除直链", symbol: "trash",
                    confirmation: "再按一次删除直链", destructive: true, disabled: isBusy,
                    action: remove)
                    .focused($focus, equals: .sourceDelete)
                    .padding(.top, TVPluginLayout.destructiveSpacing)
            }
            .focusSection()
        }
        .defaultFocus($focus, .streamTitle)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(perform: cancel)
        .onDisappear { changeTask?.cancel() }
        .onChange(of: appViewModel.remoteInputService.lastEvent?.id) {
            guard !isBusy, let event = appViewModel.remoteInputService.lastEvent else { return }
            switch event.field {
            case .url: address = event.value
            case .title: title = event.value
            case .config:
                if let url = event.url { address = url }
                if let value = event.title { title = value }
            case .search, .cookie: return
            }
            message = nil
        }
    }

    private func save() {
        guard !isBusy, !name.isEmpty, !url.isEmpty else { return }
        message = nil
        changeTask = Task {
            defer { changeTask = nil }
            let classifier = UnifiedSourceInputClassifier(pluginSourceManager: appViewModel.pluginSourceManager)
            let result = await classifier.resolve(url, mode: .directStream)
            guard !Task.isCancelled else { return }
            guard case let .directStream(validatedURL, _) = result else {
                if case let .failure(reason) = result { message = reason }
                focus = .streamURL
                return
            }
            let service = appViewModel.bookmarkService
            guard var updated = service.bookmark(id: bookmark.id) else {
                message = "此直链已被删除。"
                return
            }
            guard !service.bookmarks.contains(where: {
                $0.id != bookmark.id && $0.url.trimmingCharacters(in: .whitespacesAndNewlines) == validatedURL
            }) else {
                message = "此地址已在「我的直链」中。"
                focus = .streamURL
                return
            }
            updated.title = name
            updated.url = validatedURL
            await service.update(updated)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private func remove() {
        guard !isBusy else { return }
        isRemoving = true
        changeTask = Task {
            defer {
                changeTask = nil
                isRemoving = false
            }
            await appViewModel.bookmarkService.remove(bookmark)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private func cancel() {
        changeTask?.cancel()
        dismiss()
    }
}

private extension UnifiedSourceInputMode {
    var tvTitle: String {
        switch self {
        case .auto: "自动识别"
        case .directStream: "直链"
        case .playlist: "播放列表"
        case .pluginSource: "订阅源"
        }
    }
}

struct TVFullPluginSourceInputView: View {
    let onAdded: @MainActor () async -> Void

    private enum Step {
        case input
        case directStream(url: String)
        case playlist(url: String, preview: PlaylistPreview)
    }

    @Environment(AppState.self) private var appViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var inputURL = ""
    @State private var selectedMode: UnifiedSourceInputMode = .auto
    @State private var step = Step.input
    @State private var inputTask: Task<Void, Never>?
    @State private var localErrorMessage: String?
    @State private var title = ""
    @State private var suggestedName: String?
    @State private var playlistIconURL = ""
    @State private var player: RoomInfoViewModel?
    @FocusState private var focusedField: TVFullPluginFocus?

    private var trimmedURL: String { inputURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isProcessing: Bool { inputTask != nil }

    private var initialFocus: TVFullPluginFocus {
        switch step {
        case .input: .inputField
        case .directStream: .streamTitle
        case .playlist: .playlistName
        }
    }

    var body: some View {
        Group {
            if let player {
                // Replace the completed form within this cover. The player owns Back and Play/Pause.
                DetailPlayerView { presented, _ in
                    if !presented { dismiss() }
                }
                .environment(player)
                .environment(appViewModel)
                .ignoresSafeArea()
            } else {
                TVPluginRemoteInputLayout {
                    VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
                        switch step {
                        case .input:
                            sourceColumn
                        case let .directStream(url):
                            streamColumn(url: url)
                        case let .playlist(url, preview):
                            playlistColumn(sourceURL: url, preview: preview)
                        }
                        TVFullOperationRow(title: backTitle, symbol: "chevron.left", action: goBack)
                            .focused($focusedField, equals: .inputCancel)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
                .tvFullUIBackCommand(perform: goBack)
                .defaultFocus($focusedField, initialFocus)
                .onChange(of: appViewModel.remoteInputService.lastEvent?.id) { receiveInput() }
                .onDisappear { inputTask?.cancel() }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
    }

    private var backTitle: String {
        if case .input = step { return "取消" }
        return isProcessing ? "关闭" : "返回"
    }

    private func goBack() {
        if isProcessing {
            inputTask?.cancel()
            dismiss()
        } else if case .input = step {
            dismiss()
        } else {
            step = .input
            localErrorMessage = nil
            focusedField = .inputField
        }
    }

    private func receiveInput() {
        guard !isProcessing, let event = appViewModel.remoteInputService.lastEvent else { return }
        switch event.field {
        case .url:
            if case .playlist = step, focusedField == .playlistIcon {
                playlistIconURL = event.value
            } else {
                replaceAddress(event.value)
            }
        case .config:
            if let url = event.url, url != inputURL { title = "" }
            if let url = event.url { replaceAddress(url) }
            if let receivedTitle = event.title {
                title = receivedTitle
                suggestedName = nil
            }
        case .title:
            title = event.value
            suggestedName = nil
        case .search, .cookie:
            return
        }
        localErrorMessage = nil
    }

    private func replaceAddress(_ address: String) {
        if address.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedURL {
            playlistIconURL = ""
            step = .input
            focusedField = .inputField
        }
        inputURL = address
        localErrorMessage = nil
    }

    private func suggestName(_ suggestion: String?) {
        guard trimmedTitle.isEmpty || title == suggestedName else { return }
        suggestedName = suggestion
        title = suggestion ?? ""
    }

    @ViewBuilder
    private var sourceColumn: some View {
        TVFullPluginSectionHeader(title: "添加来源")
        HStack(spacing: TVPluginLayout.infoSpacing) {
            ForEach(UnifiedSourceInputMode.allCases, id: \.self) { mode in
                let selected = mode == selectedMode
                Button {
                    selectedMode = mode
                    localErrorMessage = nil
                } label: {
                    HStack(spacing: 8) {
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        Text(mode.tvTitle)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TVFullUIPillButtonStyle(idleFill: selected
                    ? TVFullUISurface.selectedFill : TVFullUISurface.cardFill))
                .focusEffectDisabled()
                .focused($focusedField, equals: .inputMode(mode))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .disabled(isProcessing)
        .focusSection()
        TextField("输入链接地址或订阅口令", text: Binding(get: { inputURL }, set: replaceAddress))
            .accessibilityLabel("链接地址或订阅口令")
            .disabled(isProcessing)
            .focused($focusedField, equals: .inputField)
            .onSubmit(handleAdd)
        TVSourceFormError(message: localErrorMessage)
        TVFullOperationRow(title: isProcessing ? "正在读取来源…" : "添加", symbol: "plus",
            disabled: trimmedURL.isEmpty, isLoading: isProcessing, isPrimary: true, action: handleAdd)
            .focused($focusedField, equals: .inputAdd)
    }

    private func handleAdd() {
        let input = trimmedURL
        guard !input.isEmpty, !isProcessing else { return }
        localErrorMessage = nil
        inputTask = Task {
            defer { inputTask = nil }
            let classifier = UnifiedSourceInputClassifier(pluginSourceManager: appViewModel.pluginSourceManager)
            let result = await classifier.resolve(input, mode: selectedMode)
            guard !Task.isCancelled else { return }
            switch result {
            case let .directStream(url, suggestedTitle):
                suggestName(suggestedTitle)
                step = .directStream(url: url)
                focusedField = .streamTitle
            case let .playlist(url, preview):
                suggestName(preview.title)
                step = .playlist(url: url, preview: preview)
                focusedField = .playlistName
            case .pluginSources:
                await onAdded()
                guard !Task.isCancelled else { return }
                dismiss()
            case let .failure(message):
                localErrorMessage = message
                focusedField = .inputField
            }
        }
    }

    @ViewBuilder
    private func streamColumn(url: String) -> some View {
        TVFullPluginSectionHeader(title: "添加直链")
        Text(verbatim: abbreviatedURL(url))
            .font(TVFullUIType.cardMeta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        TextField("标题", text: $title)
            .disabled(isProcessing)
            .focused($focusedField, equals: .streamTitle)
            .onSubmit { focusedField = .inputAdd }
        TVFullOperationRow(title: "保存并播放", symbol: "play.fill",
            disabled: trimmedTitle.isEmpty || isProcessing, isPrimary: true) {
                saveStream(url: url, play: true)
            }
            .focused($focusedField, equals: .inputAdd)
        TVFullOperationRow(title: "仅保存", symbol: "bookmark",
            disabled: trimmedTitle.isEmpty || isProcessing) {
                saveStream(url: url, play: false)
            }
            .focused($focusedField, equals: .saveOnly)
    }

    private func saveStream(url: String, play: Bool) {
        let name = trimmedTitle
        guard !name.isEmpty, !isProcessing else { return }
        inputTask = Task {
            defer { inputTask = nil }
            guard !Task.isCancelled else { return }
            let bookmark = await StreamBookmarkService.shared.addOrUpdate(title: name, url: url)
            guard !Task.isCancelled else { return }
            guard play else { dismiss(); return }
            let room = LiveModel.directStream(from: bookmark)
            appViewModel.historyViewModel.addHistory(room: room)
            let model = RoomInfoViewModel(currentRoom: room, appViewModel: appViewModel,
                enterFromLive: true, roomType: .live)
            model.roomList = [room]
            player = model
        }
    }

    @ViewBuilder
    private func playlistColumn(sourceURL: String, preview: PlaylistPreview) -> some View {
        TVFullPluginSectionHeader(title: "添加播放列表")
        Text("\(preview.channelCount) 个频道 · \(preview.groupCount) 个分组")
            .font(TVFullUIType.cardMeta)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        TextField("播放列表名称（必填）", text: $title)
            .font(.body)
            .disabled(isProcessing)
            .lineLimit(1)
            .accessibilityLabel("播放列表名称")
            .focused($focusedField, equals: .playlistName)
            .onSubmit { focusedField = .playlistIcon }
        TextField("图标地址（可选）", text: $playlistIconURL)
            .font(.body)
            .disabled(isProcessing)
            .lineLimit(1)
            .accessibilityLabel("图标地址（可选）")
            .focused($focusedField, equals: .playlistIcon)
            .onSubmit { focusedField = .inputAdd }
        TVSourceFormError(message: localErrorMessage)
        TVFullOperationRow(title: isProcessing ? "添加中…" : "添加", symbol: "plus",
            disabled: trimmedTitle.isEmpty, isLoading: isProcessing, isPrimary: true) {
                addPlaylist(sourceURL: sourceURL, preview: preview)
            }
            .focused($focusedField, equals: .inputAdd)
    }

    private func addPlaylist(sourceURL: String, preview: PlaylistPreview) {
        guard !trimmedTitle.isEmpty, !isProcessing else { return }
        localErrorMessage = nil
        inputTask = Task {
            defer { inputTask = nil }
            do {
                let reserved = await reservedPlaylistNames()
                try Task.checkCancellation()
                let icon = playlistIconURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let instance = try await PlaylistInstanceStore.shared.addAsync(
                    name: trimmedTitle,
                    iconURL: icon,
                    sourceURL: sourceURL,
                    reservedNames: reserved
                )
                await PlaylistPlatformService.shared.seed(preview, for: instance)
                if !icon.isEmpty { await PlaylistIconCache.fetch(iconURL: icon) }
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                localErrorMessage = PlaylistPlatformService.userMessage(for: error)
                focusedField = .playlistName
            }
        }
    }
}
