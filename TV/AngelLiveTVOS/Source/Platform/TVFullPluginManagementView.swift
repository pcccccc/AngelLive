import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDependencies

/// FullUI owns its shelf navigation and leaves the ShellUI entry points intact.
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
    @State private var showAddSource = false
    @State private var loadedCatalog = false
    @State private var operationInProgress = false
    @State private var focusToRestore: TVFullPluginFocus = .summary
    @State private var lastManagementFocus: TVFullPluginFocus = .summary
    @State private var lastInstalledID: String?
    @State private var lastAvailableID: String?
    @FocusState private var focusedAction: TVFullPluginFocus?
    @State private var deferredUninstall: PluginDeferredUninstall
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
            uninstall: { id in
                let removed = pluginSourceManager.uninstallPlugin(pluginId: id)
                if removed {
                    PluginAppGroupSync.syncToAppGroup()
                    Task { await pluginAvailability.refresh() }
                }
                return removed
            }
        ))
    }

    var body: some View {
        let nextCompletionDeadline = completionDeadlines.values.min()
        let managementIsVisible = selectedPlugin == nil && !showSources && !showAddSource
        let showsConsent = consentService.isPresenting && managementIsVisible
        ScrollView {
            #if DEBUG
            if audit != nil { shelves(host: nil) } else { hostShelves }
            #else
            hostShelves
            #endif
        }
        .scrollClipDisabled()
        .toolbar(.hidden, for: .navigationBar)
        .defaultFocus($focusedAction, .summary)
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
            if let id = deferredUninstall.pendingUninstallPluginId,
               let deadline = deferredUninstall.pendingUninstallDeadline {
                TVPluginUndoNotice(name: pluginSourceManager.managementDisplayName(for: id),
                    deadline: deadline, undo: undoUninstall)
                    .focused($focusedAction, equals: .undo)
                    .padding(.horizontal, TVPluginLayout.pageMargin)
                    .padding(.bottom, TVPluginLayout.topMargin)
                    .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
            }
        }
        .animation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion),
                   value: deferredUninstall.pendingUninstallPluginId)
        .disabled(showsConsent)
        .allowsHitTesting(!showsConsent)
        .accessibilityHidden(showsConsent)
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
            guard selectedPlugin == nil, !showSources, !showAddSource else { return }
            if consentService.isPresenting { consentService.resolve(false) } else { closeManagement() }
        }
        .onChange(of: focusedAction) { _, focus in
            guard !showsConsent, let focus else { return }
            lastManagementFocus = focus
            if case .installed(let id) = focus { lastInstalledID = id }
            if case .available(let id) = focus { lastAvailableID = id }
        }
        .onChange(of: showsConsent) { wasShowing, isShowing in
            if isShowing {
                focusToRestore = lastManagementFocus
            } else if wasShowing && managementIsVisible {
                restoreManagementFocus(focusToRestore)
            }
        }
        .task {
            guard !Task.isCancelled else { return }
            guard !loadedCatalog else { rebuildShelves(); return }
            loadedCatalog = true
            seenInstallSuccesses = installSuccesses
            seenUpdateSuccesses = updateSuccesses
            rebuildShelves()
            #if DEBUG
            if audit != nil {
                pluginSourceManager.consentRequester = consentService
                hasChecked = true
                return
            }
            #endif
            if let action = appViewModel.pendingPluginManagementAction {
                appViewModel.pendingPluginManagementAction = nil
                startOperation {
                    await reloadCatalog()
                    guard !Task.isCancelled else { return }
                    await runAutoAction(action)
                }
            } else {
                await reloadCatalog()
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
                rebuildShelves()
            }
        }
        .onChange(of: installSuccesses) { rebuildShelves() }
        .onChange(of: updateSuccesses) { rebuildShelves() }
        .onChange(of: pluginAvailability.catalogRevision) { rebuildShelves() }
        .onChange(of: pluginSourceManager.remotePlugins.map(\.id)) { rebuildShelves() }
        .onChange(of: pluginSourceManager.latestRemoteItemsByPluginId) { rebuildShelves() }
        .onChange(of: pluginSourceManager.installBatch.isRunning) { _, running in
            if !running { rebuildShelves() }
        }
        .onChange(of: deferredUninstall.pendingUninstallPluginId) { _, pending in
            let wasOnUndo = (focusedAction ?? lastManagementFocus) == .undo
            rebuildShelves()
            if pending == nil, wasOnUndo {
                restoreManagementFocus(focusToRestore)
            }
        }
        .fullScreenCover(item: $selectedPlugin, onDismiss: {
            restoreManagementFocus(deferredUninstall.pendingUninstallPluginId == nil ? focusToRestore : .undo)
        }) { selection in
            TVFullPluginDetailView(pluginID: selection.id, manager: pluginSourceManager,
                availability: pluginAvailability,
                performAction: performPluginAction, install: installPlugin, uninstall: stageUninstall,
                onClose: { selectedPlugin = nil })
                .environment(appViewModel)
                .environment(consentService)
        }
        .fullScreenCover(isPresented: $showSources, onDismiss: { restoreManagementFocus(focusToRestore) }) {
            TVFullPluginSourcesView(manager: pluginSourceManager,
                onClose: { showSources = false }, refreshCatalog: refreshAfterSourceAdded,
                refreshAfterMutation: refreshAfterMutation, commitUninstall: commitUninstall)
                .environment(appViewModel)
        }
        .fullScreenCover(isPresented: $showAddSource, onDismiss: { restoreManagementFocus(focusToRestore) }) {
            TVFullPluginSourceInputView(onAdded: refreshAfterSourceAdded)
                .environment(appViewModel)
        }
        .onDisappear {
            if selectedPlugin == nil && !showSources && !showAddSource {
                consentService.endFullUIPresentation()
                commitUninstall()
            }
        }
        .background {
            TVFullPluginConsentLifetime(consent: consentService)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    private var hostShelves: some View {
        TVPluginHostDataReader { shelves(host: $0) }
    }

    private func shelves(host: TVPluginHostData?) -> some View {
        let completingIDs = Set(completionDeadlines.keys)
        let canStart = host != nil && !operationInProgress && !pluginSourceManager.isManagementBusy
        let availableCount = installableIDs.count
        return VStack(alignment: .leading, spacing: TVPluginLayout.sectionSpacing) {
            TVPluginManagementHeader(manager: pluginSourceManager, ids: installedIDs,
                availableCount: availableCount, hasChecked: hasChecked, canStart: canStart,
                playlistCount: host?.playlistCount ?? 0, focus: $focusedAction,
                summaryAction: performSummaryAction, sources: openSources, addSource: openAddSource)
                .padding(.horizontal, TVPluginLayout.pageMargin)
            if !installedIDs.isEmpty {
                TVPluginShelf(title: "已安装", ids: installedIDs, installed: true, host: host,
                    completingIDs: completingIDs, manager: pluginSourceManager, availability: pluginAvailability,
                    focus: $focusedAction, open: openPlugin, action: performPluginAction,
                    installableCount: availableCount)
            }
            TVPluginShelf(title: "发现", ids: availableIDs, installed: false, host: host,
                completingIDs: completingIDs, manager: pluginSourceManager, availability: pluginAvailability,
                focus: $focusedAction, open: openPlugin, action: performPluginAction,
                installableCount: availableCount, installAll: installAllAvailable, stop: stopOperation,
                moveFromInstallAll: moveFromInstallAll)
            if !availableIDs.isEmpty, let message = pluginSourceManager.errorMessage {
                TVPluginEmptyState(title: "操作未完成", message: TVPluginStatus.failureReason(message))
                    .padding(.horizontal, TVPluginLayout.pageMargin)
            }
        }
        .padding(.vertical, TVPluginLayout.topMargin)
    }

    private var installedShelfFocus: TVFullPluginFocus {
        let id = lastInstalledID.flatMap { installedIDs.contains($0) ? $0 : nil } ?? installedIDs.first
        return id.map(TVFullPluginFocus.installed) ?? .summary
    }

    private func moveFromInstallAll(_ direction: MoveCommandDirection) {
        switch direction {
        case .up: focusedAction = installedShelfFocus
        case .down:
            let id = lastAvailableID.flatMap { availableIDs.contains($0) ? $0 : nil } ?? availableIDs.first
            if let id { focusedAction = .available(id) }
        default: break
        }
    }

    private var installSuccesses: Set<String> {
        Set(pluginSourceManager.installBatch.outcomes.compactMap { $0.value == .installed ? $0.key : nil })
    }

    private var updateSuccesses: Set<String> {
        Set(pluginSourceManager.updateBatch.outcomes.compactMap { $0.value == .updated ? $0.key : nil })
    }

    private func rebuildShelves() {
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
        guard selectedPlugin == nil, !showSources, !showAddSource, !consentService.isPresenting else { return }
        if let focus = focusedAction {
            restoreManagementFocus(focus)
        } else if lastManagementFocus == .installAll {
            restoreManagementFocus(.installAll)
        }
    }

    private func openPlugin(_ id: String) {
        guard !pluginSourceManager.installBatch.isRunning, !consentService.isPresenting else { return }
        #if DEBUG
        if audit != nil {
            if pluginSourceManager.installedVersion(for: id) == nil { installPlugin(id) }
            return
        }
        #endif
        commitUninstall()
        focusToRestore = pluginSourceManager.installedVersion(for: id) == nil ? .available(id) : .installed(id)
        selectedPlugin = TVFullPluginSelection(id: id)
    }

    private func restoreManagementFocus(_ target: TVFullPluginFocus) {
        let destination: TVFullPluginFocus
        switch target {
        case .installed(let id) where !installedIDs.contains(id):
            destination = availableIDs.contains(id) ? .available(id) : .summary
        case .available(let id) where installedIDs.contains(id): destination = .installed(id)
        case .available(let id) where !availableIDs.contains(id): destination = .summary
        case .installAll where !TVPluginStatus.canFocusInstallAll(manager: pluginSourceManager, count: installableIDs.count):
            destination = installableIDs.first.map(TVFullPluginFocus.available) ?? installedShelfFocus
        case .undo where deferredUninstall.pendingUninstallPluginId == nil: destination = .summary
        default: destination = target
        }
        if focusedAction != destination { focusedAction = destination }
    }

    private func openSources() {
        guard !pluginSourceManager.isManagementBusy, !consentService.isPresenting else { return }
        commitUninstall()
        focusToRestore = focusedAction ?? .sources
        showSources = true
    }

    private func openAddSource() {
        guard !operationInProgress, !pluginSourceManager.isManagementBusy, !consentService.isPresenting else { return }
        commitUninstall()
        focusToRestore = focusedAction ?? .summary
        showAddSource = true
    }

    private func closeManagement() {
        consentService.endFullUIPresentation()
        commitUninstall()
        onClose()
    }

    private func stageUninstall(_ id: String) {
        guard let index = installedIDs.firstIndex(of: id) else { return }
        let neighbor = index + 1 < installedIDs.count ? installedIDs[index + 1] :
            (index > 0 ? installedIDs[index - 1] : nil)
        guard deferredUninstall.stageUninstall(pluginId: id) else { return }
        focusToRestore = neighbor.map(TVFullPluginFocus.installed) ?? .summary
        withAnimation(TVFullUIMotion.shelfGraduation(reduceMotion: reduceMotion)) { rebuildShelves() }
        selectedPlugin = nil
    }

    private func commitUninstall() {
        _ = deferredUninstall.commitPendingUninstall()
        _ = pluginSourceManager.commitPendingUninstall()
    }

    private func undoUninstall() {
        guard let id = deferredUninstall.pendingUninstallPluginId else { return }
        guard let deadline = deferredUninstall.pendingUninstallDeadline, deadline > .now else {
            commitUninstall()
            return
        }
        deferredUninstall.undoPendingUninstall()
        withAnimation(TVFullUIMotion.shelfGraduation(reduceMotion: reduceMotion)) { rebuildShelves() }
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
        case .unchecked, .current:
            if pluginSourceManager.sourceURLs.isEmpty { openAddSource() }
            else if installedIDs.isEmpty, let id = installableIDs.first {
                if installableIDs.count > 1 { installAllAvailable() }
                else { openPlugin(id) }
            } else { checkUpdates() }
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
        commitUninstall()
        operationInProgress = true
        consentService.startFullUIOperation {
            defer { operationInProgress = false }
            await action()
        }
    }

    private func reloadCatalog() async {
        guard !pluginSourceManager.isManagementBusy else { return }
        await pluginSourceManager.fetchAllSourceIndexes()
        hasChecked = !pluginSourceManager.sourceURLs.isEmpty &&
            TVPluginStatus.sourceFailures(manager: pluginSourceManager).isEmpty
        rebuildShelves()
    }

    private func refreshAfterMutation() async {
        #if DEBUG
        if audit != nil {
            rebuildShelves()
            return
        }
        #endif
        PluginAppGroupSync.syncToAppGroup()
        await pluginAvailability.refresh()
        await pluginSourceManager.refreshCatalogFromLoadedSources()
        rebuildShelves()
    }

    private func refreshAfterSourceAdded() async {
        await pluginSourceManager.refreshCatalogFromLoadedSources(displaysAllSources: true)
        rebuildShelves()
        if installableIDs.count > 1 { focusToRestore = .installAll }
    }

    private func runAutoAction(_ action: PluginManagementAutoAction) async {
        switch action {
        case .oneClickInstall:
            await appViewModel.pluginSourceSyncService.performOneClickInstall(
                pluginSourceManager: pluginSourceManager, pluginAvailability: pluginAvailability,
                consentRequester: consentService)
        case .deepLinkInstall(let input):
            let added = await pluginSourceManager.addSourceFromInput(input)
            guard !added.isEmpty else { return }
            await pluginSourceManager.fetchAllSourceIndexes()
            let ids = pluginSourceManager.catalogPlugins(forSourceURLs: added)
                .filter { pluginSourceManager.installedVersion(for: $0.id) == nil }
                .map(\.id)
            _ = await pluginSourceManager.installPlugins(pluginIds: ids, sourceURLs: added)
        }
        await refreshAfterMutation()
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
    case sourceAdd, sourceRefresh, sourceDelete, sourceDeleteAll, sourceBack, sourceEdit
    case inputField, inputAdd, inputCancel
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
                    Text("· \(version.hasPrefix("v") ? version : "v" + version)")
                        .monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
            }
            .font(TVFullUIType.cardMeta)
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 10) {
                if let host = sourceHost {
                    Text("来自 \(host)").lineLimit(2).truncationMode(.middle)
                }
                Text(needsLogin ? (credentials.isLoggedIn(pluginId: pluginID) ? "已登录" : "需要登录") : "不需要登录")
                if manager.hasUpdate(for: pluginID), let latest = manager.latestVersion(for: pluginID) {
                    Text("可更新至 \(latest)").monospacedDigit().lineLimit(1).truncationMode(.middle)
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
                    inPluginDetail: true, action: primaryAction)
                    .focused($focus, equals: .detailAction)
                    .accessibilityIdentifier("plugins.detail.primary")
            }
            if canLogin {
                TVPluginConfirmRow(title: "账号登录", symbol: "person.crop.circle", inPluginDetail: true) {
                    showLogin = true
                }
                .focused($focus, equals: .detailLogin)
            }
            if hasInlineConsent {
                TVPluginConfirmRow(title: "取消安装", symbol: "xmark", inPluginDetail: true, action: close)
            }
            if installed {
                TVPluginConfirmRow(title: "卸载插件", symbol: "trash", confirmation: "再按一次卸载",
                    destructive: true, disabled: manager.isManagementBusy, inPluginDetail: true,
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
        .task(id: availability.catalogRevision) {
            manifest = try? LiveParsePlugins.shared.resolveManifest(pluginId: pluginID).manifest
            features = PlatformCapability.declaredFeatures(forPluginId: pluginID) ?? []
        }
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
                    Text("更新日志" + (release.map { " · \($0)" } ?? "")).font(TVFullUIType.panelSection)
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

private struct TVFullPluginSourcesView: View {
    let manager: PluginSourceManager
    let onClose: () -> Void
    let refreshCatalog: @MainActor () async -> Void
    let refreshAfterMutation: () async -> Void
    let commitUninstall: () -> Void
    @Environment(AppState.self) private var appViewModel
    @State private var selectedSource: TVFullSourceSelection?
    @State private var selectedPlaylist: PlaylistInstance?
    @State private var showAddSource = false
    @State private var playlists = PlaylistInstanceStore.shared.all()
    @FocusState private var focus: TVFullPluginFocus?
    @State private var savedFocus: TVFullPluginFocus = .sourceAdd

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVPluginLayout.sectionSpacing) {
                HStack {
                    Text("来源").font(TVFullUIType.pageTitle)
                        .padding(.leading, -TVPluginLayout.titleInkInset)
                    Spacer()
                    TVFullOperationRow(title: "添加来源", symbol: "plus") {
                        savedFocus = .sourceAdd
                        showAddSource = true
                    }
                    .frame(width: 340).focused($focus, equals: .sourceAdd)
                }
                VStack(alignment: .leading, spacing: TVPluginLayout.headingSpacing) {
                    TVFullPluginSectionHeader(title: "插件订阅源", count: manager.sourceURLs.count)
                    if manager.sourceURLs.isEmpty {
                        TVPluginEmptyState(title: "尚未添加订阅源", message: "选择「添加来源」，用手机扫码输入订阅地址或兑换码。")
                    }
                    ForEach(manager.sourceURLs, id: \.self) { url in
                        TVFullOperationRow(title: URL(string: url)?.host() ?? url, symbol: "link",
                            trailing: sourceStatus(url),
                            trailingColor: manager.health(for: url).isFailed ? TVPluginLayout.failure : .secondary) {
                                savedFocus = .source(url)
                                selectedSource = TVFullSourceSelection(id: url)
                            }
                            .focused($focus, equals: .source(url))
                            .contextMenu {
                                Button("刷新", systemImage: "arrow.clockwise") {
                                    Task { _ = await manager.refreshSource(url) }
                                }.disabled(manager.isManagementBusy)
                                Button("查看详情", systemImage: "info.circle") {
                                    savedFocus = .source(url)
                                    selectedSource = TVFullSourceSelection(id: url)
                                }
                            }
                    }
                }.focusSection()
                VStack(alignment: .leading, spacing: TVPluginLayout.headingSpacing) {
                    TVFullPluginSectionHeader(title: "播放列表", count: playlists.count)
                    if playlists.isEmpty {
                        TVPluginEmptyState(title: "尚未添加播放列表", message: "选择「添加来源」，用手机扫码输入 M3U 播放列表地址。")
                    }
                    ForEach(playlists) { instance in
                        TVFullOperationRow(title: instance.name, symbol: "list.and.film",
                            trailing: "播放列表") {
                                savedFocus = .playlist(instance.id)
                                selectedPlaylist = instance
                            }
                            .focused($focus, equals: .playlist(instance.id))
                    }
                }.focusSection()
                TVFullOperationRow(title: "返回", symbol: "chevron.left", action: onClose)
                    .frame(width: 520).focused($focus, equals: .sourceBack)
            }
            .padding(.horizontal, TVPluginLayout.pageMargin)
            .padding(.vertical, TVPluginLayout.topMargin)
        }
        .scrollClipDisabled()
        .toolbar(.hidden, for: .navigationBar)
        .defaultFocus($focus, .sourceAdd)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(enabled: selectedSource == nil && selectedPlaylist == nil && !showAddSource, perform: onClose)
        .ignoresSafeArea()
        .background { TVFullUICanvasBackground() }
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            playlists = PlaylistInstanceStore.shared.all()
        }
        .fullScreenCover(item: $selectedSource, onDismiss: restoreFocus) { selection in
            TVFullSourceDetailView(sourceURL: selection.id, manager: manager,
                refreshAfterMutation: refreshAfterMutation, commitUninstall: commitUninstall,
                onClose: { selectedSource = nil })
        }
        .fullScreenCover(item: $selectedPlaylist, onDismiss: restoreFocus) { instance in
            TVPlaylistDetailView(instance: instance, commitUninstall: commitUninstall,
                onClose: { selectedPlaylist = nil })
                .environment(appViewModel)
        }
        .fullScreenCover(isPresented: $showAddSource, onDismiss: restoreFocus) {
            NavigationStack {
                TVFullPluginSourceInputView(onAdded: refreshCatalog)
            }
            .environment(appViewModel)
        }
    }

    private func restoreFocus() {
        if case .source(let url) = savedFocus, !manager.sourceURLs.contains(url) { savedFocus = .sourceAdd }
        if case .playlist(let id) = savedFocus, !playlists.contains(where: { $0.id == id }) { savedFocus = .sourceAdd }
        focus = savedFocus
    }

    private func sourceStatus(_ url: String) -> String {
        switch manager.health(for: url) {
        case .unknown: "未检查"
        case .checking: "检查中"
        case .healthy(let count): "\(count) 个插件"
        case .failed: "读取失败 · 查看详情"
        }
    }
}

private struct TVFullSourceSelection: Identifiable { let id: String }

private struct TVFullSourceDetailView: View {
    let sourceURL: String
    let manager: PluginSourceManager
    let refreshAfterMutation: () async -> Void
    let commitUninstall: () -> Void
    let onClose: () -> Void
    @FocusState private var focus: TVFullPluginFocus?
    @State private var isRefreshing = false
    var body: some View {
        TVFullDualColumnLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.infoSpacing) {
                Image(systemName: "link").font(.system(size: 72)).foregroundStyle(.secondary)
                Text(URL(string: sourceURL)?.host() ?? sourceURL).font(TVFullUIType.panelTitle).lineLimit(1)
                Text(sourceURL).font(TVFullUIType.body).foregroundStyle(.secondary)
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
                    disabled: manager.isManagementBusy || isRefreshing) {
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
                    disabled: manager.isManagementBusy || isRefreshing) {
                        commitUninstall()
                        manager.removeSource(sourceURL)
                        onClose()
                    }
                    .focused($focus, equals: .sourceDelete)
                    .padding(.top, TVPluginLayout.destructiveSpacing)
                TVPluginConfirmRow(title: "删除并卸载关联插件", symbol: "trash",
                    confirmation: "再按一次删除并卸载", destructive: true,
                    disabled: manager.isManagementBusy || isRefreshing) {
                        commitUninstall()
                        Task {
                            await manager.removeSourceAndAssociatedPlugins(sourceURL)
                            await refreshAfterMutation()
                            onClose()
                        }
                    }.focused($focus, equals: .sourceDeleteAll)
            }.focusSection()
        }
        .defaultFocus($focus, .sourceRefresh)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(perform: onClose)
    }
}

private struct TVPlaylistDetailView: View {
    let instance: PlaylistInstance
    let commitUninstall: () -> Void
    let onClose: () -> Void
    @Environment(AppState.self) private var appViewModel
    @State private var status: PlaylistRefreshStatus?
    @State private var isRefreshing = false
    @State private var isEditing = false
    @State private var message: String?
    @FocusState private var focus: TVFullPluginFocus?

    var body: some View {
        TVFullDualColumnLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.infoSpacing) {
                Image(systemName: "list.and.film").font(.system(size: 72)).foregroundStyle(.secondary)
                Text(instance.name).font(TVFullUIType.panelTitle).lineLimit(1)
                Text(instance.sourceURL).font(TVFullUIType.body).foregroundStyle(.secondary)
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
                    disabled: isRefreshing, action: refresh)
                    .focused($focus, equals: .sourceRefresh)
                TVFullOperationRow(title: "编辑播放列表", symbol: "pencil", disabled: isRefreshing) { isEditing = true }
                    .focused($focus, equals: .sourceEdit)
                TVFullOperationRow(title: "返回", symbol: "chevron.left", action: onClose)
                    .focused($focus, equals: .sourceBack)
                TVPluginConfirmRow(title: "删除播放列表", symbol: "trash", confirmation: "再按一次删除",
                    destructive: true, disabled: isRefreshing, action: remove)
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
        commitUninstall()
        Task {
            do {
                try PlaylistInstanceStore.shared.remove(id: instance.id)
                await PlaylistPlatformService.shared.removeCache(instanceID: instance.id)
                await appViewModel.pluginAvailability.checkAvailability()
                onClose()
            } catch { message = PlaylistPlatformService.userMessage(for: error) }
        }
    }
}

private struct TVPluginRemoteInputPanel: View {
    let title: String
    let instruction: String
    @Environment(AppState.self) private var appViewModel

    var body: some View {
        let service = appViewModel.remoteInputService
        VStack(spacing: TVPluginLayout.actionSpacing) {
            Text(title).font(TVFullUIType.panelTitle)
            Text(instruction).font(TVFullUIType.body).foregroundStyle(.secondary)
                .tvReadableCopy(centered: true)
            if service.isRunning && !service.localIPAddress.isEmpty {
                let url = "http://\(service.localIPAddress):\(service.port)/config?mode=plugins"
                Image(uiImage: Common.generateQRCode(from: url))
                    .tvFullUIQRCode()
                    .accessibilityLabel("扫码用手机输入")
                Text(url).font(TVFullUIType.cardMeta).monospacedDigit()
                    .foregroundStyle(.secondary).tvReadableCopy(centered: true)
            } else {
                ProgressView("正在启动远程输入…").font(TVFullUIType.cardMeta)
            }
        }
        .frame(maxWidth: .infinity)
    }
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
        TVFullDualColumnLayout {
            TVPluginRemoteInputPanel(title: "编辑播放列表", instruction: "用手机扫码填写播放列表地址和名称。")
        } right: {
            VStack(spacing: TVPluginLayout.actionSpacing) {
                Group {
                    TextField("名称", text: $name).focused($focus, equals: .playlistName)
                    TextField("播放列表地址", text: $source).focused($focus, equals: .playlistURL)
                    TextField("图标地址（可选）", text: $icon).focused($focus, equals: .playlistIcon)
                }
                .disabled(isSaving)
                if let message {
                    Text(message).font(TVFullUIType.cardMeta).foregroundStyle(TVPluginLayout.failure).tvReadableCopy()
                }
                TVFullOperationRow(title: isSaving ? "保存中" : "保存", symbol: "checkmark",
                    disabled: isSaving, action: save)
                TVFullOperationRow(title: "取消", symbol: "chevron.left", action: cancel)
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
                try Task.checkCancellation()
                let reserved = Set(LiveParseJSPlatformManager.availablePlatforms
                    .filter { !PlaylistPlatformIdentity.isPlaylist($0.pluginId) }.map(\.displayName))
                let updated = try PlaylistInstanceStore.shared.update(id: instance.id, name: name,
                    iconURL: icon, sourceURL: source, reservedNames: reserved)
                if let preview { await PlaylistPlatformService.shared.seed(preview, for: updated) }
                if let icon = updated.iconURL, !icon.isEmpty { await PlaylistIconCache.fetch(iconURL: icon) }
                await appViewModel.pluginAvailability.checkAvailability()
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

private struct TVFullPluginSourceInputView: View {
    let onAdded: @MainActor () async -> Void

    @Environment(AppState.self) private var appViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var inputURL = ""
    @State private var inputTask: Task<Void, Never>?
    @State private var localErrorMessage: String?
    @State private var playlistPreview: PlaylistPreview?
    @State private var playlistURL: String?
    @State private var playlistName = ""
    @State private var remoteName: String?
    @State private var playlistIconURL = ""
    @FocusState private var focusedField: TVFullPluginFocus?

    private var trimmedURL: String {
        inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isProcessing: Bool { inputTask != nil }

    var body: some View {
        TVFullDualColumnLayout {
            TVPluginRemoteInputPanel(title: "添加来源", instruction: "用手机扫码输入订阅地址、兑换码或 M3U 播放列表地址。")
        } right: {
            inputColumn
        }
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
        .tvFullUIBackCommand(perform: cancel)
        .defaultFocus($focusedField, playlistURL == nil ? .inputField : .playlistName)
        .onDisappear { inputTask?.cancel() }
        .onChange(of: appViewModel.remoteInputService.lastEvent?.id) {
            guard !isProcessing, let event = appViewModel.remoteInputService.lastEvent else { return }
            switch event.field {
            case .url:
                if playlistURL != nil {
                    playlistIconURL = event.value
                } else {
                    inputURL = event.value
                }
            case .config:
                if let url = event.url {
                    if let playlistURL, playlistURL != url {
                        self.playlistURL = nil
                        playlistPreview = nil
                        focusedField = .inputField
                    }
                    inputURL = url
                }
                if playlistName.isEmpty || playlistName == remoteName {
                    remoteName = event.title
                    playlistName = event.title ?? ""
                }
                localErrorMessage = nil
            case .title:
                playlistName = event.value
            case .search, .cookie:
                break
            }
        }
    }

    @ViewBuilder
    private var inputColumn: some View {
        if let playlistURL {
            playlistColumn(sourceURL: playlistURL)
        } else {
            sourceColumn
        }
    }

    private func cancel() {
        inputTask?.cancel()
        dismiss()
    }

    /// 地址内容是 m3u 播放列表：填写平台名称（必填）与图标地址(可选)后添加。
    private func playlistColumn(sourceURL: String) -> some View {
        let trimmedName = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
            TVFullPluginSectionHeader(title: "添加播放列表")
            if let preview = playlistPreview {
                Text("\(preview.channelCount) 个频道 · \(preview.groupCount) 个分组")
                    .font(TVFullUIType.cardMeta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // 两个输入框固定同一字号与宽度，避免随内容长度各自缩放。
            TextField("平台名称（必填）", text: $playlistName)
                .font(.body)
                .disabled(isProcessing)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("平台名称")
                .focused($focusedField, equals: .playlistName)
                .onSubmit { focusedField = .playlistIcon }
            TextField("图标地址（可选）", text: $playlistIconURL)
                .font(.body)
                .disabled(isProcessing)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("图标地址(可选)")
                .focused($focusedField, equals: .playlistIcon)
                .onSubmit { focusedField = .inputAdd }

            if let localErrorMessage {
                Text(localErrorMessage)
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(TVPluginLayout.failure)
                    .tvReadableCopy()
                    .fixedSize(horizontal: false, vertical: true)
            }

            TVFullOperationRow(
                title: isProcessing ? "添加中…" : "添加",
                symbol: "plus",
                disabled: trimmedName.isEmpty || isProcessing,
                action: { addPlaylist(sourceURL: sourceURL) }
            )
            .focused($focusedField, equals: .inputAdd)

            TVFullOperationRow(title: "取消", symbol: "chevron.left", action: cancel)
                .focused($focusedField, equals: .inputCancel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func addPlaylist(sourceURL: String) {
        guard !isProcessing else { return }
        localErrorMessage = nil
        inputTask = Task {
            defer { inputTask = nil }
            do {
                let preview: PlaylistPreview
                if let playlistPreview {
                    preview = playlistPreview
                } else {
                    preview = try await PlaylistPlatformService.shared.preview(sourceURL: sourceURL)
                }
                try Task.checkCancellation()
                let reserved = Set(LiveParseJSPlatformManager.availablePlatforms
                    .filter { !PlaylistPlatformIdentity.isPlaylist($0.pluginId) }
                    .map(\.displayName))
                let icon = playlistIconURL.trimmingCharacters(in: .whitespacesAndNewlines)
                let instance = try PlaylistInstanceStore.shared.add(
                    name: playlistName,
                    iconURL: icon,
                    sourceURL: sourceURL,
                    reservedNames: reserved
                )
                await PlaylistPlatformService.shared.seed(preview, for: instance)
                if !icon.isEmpty { await PlaylistIconCache.fetch(iconURL: icon) }
                await appViewModel.pluginAvailability.checkAvailability()
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                localErrorMessage = PlaylistPlatformService.userMessage(for: error)
            }
        }
    }

    private var sourceColumn: some View {
        VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
            TVFullPluginSectionHeader(title: "订阅地址、兑换码或 M3U 地址")
            TextField("输入订阅地址、兑换码或 M3U 地址", text: $inputURL)
                .accessibilityLabel("订阅地址、兑换码或 M3U 地址")
                .disabled(isProcessing)
                .focused($focusedField, equals: .inputField)
                .onSubmit(handleAdd)

            if let error = localErrorMessage ?? appViewModel.pluginSourceManager.errorMessage,
               !error.isEmpty {
                Text(error)
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(TVPluginLayout.failure)
                    .tvReadableCopy()
                    .fixedSize(horizontal: false, vertical: true)
            }

            TVFullOperationRow(
                title: isProcessing ? "正在读取来源…" : "添加",
                symbol: "plus",
                disabled: trimmedURL.isEmpty || isProcessing,
                action: handleAdd
            )
            .focused($focusedField, equals: .inputAdd)

            TVFullOperationRow(title: "取消", symbol: "chevron.left", action: cancel)
                .focused($focusedField, equals: .inputCancel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func handleAdd() {
        let input = trimmedURL
        guard !input.isEmpty, !isProcessing else { return }
        localErrorMessage = nil
        inputTask = Task {
            defer { inputTask = nil }
            let addedURLs: [String]
            switch await appViewModel.pluginSourceManager.addSourceOrDetectPlaylist(input) {
            case .playlist(let url):
                guard !Task.isCancelled else { return }
                do {
                    playlistPreview = try await PlaylistPlatformService.shared.preview(sourceURL: url)
                } catch {
                    guard !Task.isCancelled else { return }
                    localErrorMessage = PlaylistPlatformService.userMessage(for: error)
                }
                guard !Task.isCancelled else { return }
                playlistURL = url
                focusedField = .playlistName
                return
            case .sources(let urls):
                addedURLs = urls
            }
            if !addedURLs.isEmpty {
                await onAdded()
                guard !Task.isCancelled else { return }
                inputURL = ""
                dismiss()
            } else if !Task.isCancelled && appViewModel.pluginSourceManager.errorMessage == nil {
                localErrorMessage = "无法解析为订阅源，请确认地址或兑换码有效。"
            }
        }
    }
}
