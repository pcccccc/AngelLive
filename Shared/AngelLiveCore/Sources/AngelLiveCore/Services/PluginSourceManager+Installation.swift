import Foundation

extension PluginSourceManager {
    @MainActor public func installationProgress(for pluginId: String) -> PluginInstallationProgress? {
        installationProgressStore.values[pluginId]
    }

    /// The number of queued and active plugin installs or updates.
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

    /// Number of completed installs in the current install-all batch.
    @MainActor public var installCompletedCount: Int {
        installTotalCount > 0 ? installBatch.outcomes.count : 0
    }

    /// 是否有插件正在安装
    public var isInstalling: Bool {
        remotePlugins.contains { $0.installState == .installing }
    }

    // MARK: - 安装插件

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

    /// Choose the consent and download policies from the installed catalog at batch start.
    @MainActor
    public func installAll(consentRequester: (any PluginInstallConsentRequesting)?) async -> Int {
        let pluginsInstalled = hasInstalledPlugins()
        return await installAll(
            consentRequester: consentRequester ?? self.consentRequester,
            consentDenialPolicy: pluginsInstalled ? .cancelBatch : .skipLoginPlugins,
            streamsInstalls: pluginsInstalled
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

    // MARK: - 更新检查与授权

    public func hasUpdate(for pluginId: String) -> Bool {
        guard !isPinned(for: pluginId),
              let installedVersion = installedVersion(for: pluginId),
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
        guard !isPinned(for: pluginId),
              hasUpdate(for: pluginId),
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
        guard !isPinned(for: pluginId),
              let candidate = latestCandidates[pluginId], hasUpdate(for: pluginId),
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
}
