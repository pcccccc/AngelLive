import Foundation

extension PluginSourceManager {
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
                PersistentSyncRetryCoordinator.shared.isPluginSyncEnabled
                    ? "暂时无法加载订阅源，请稍后重试或联系订阅源提供者。"
                    : "暂时无法拉取插件索引"
            )
        }
        return .sources([primary])
    }

    @MainActor
    private func applyFetchedIndex(_ index: LiveParseRemotePluginIndex, sourceURL: String) {
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sourcePluginIds[trimmed] = Set(index.plugins.map(\.pluginId))
        updateSourceCatalog(index.plugins, sourceURL: trimmed)
        saveSourcePluginIds()
        sourceHealth[trimmed] = .healthy(pluginCount: index.plugins.count)
        sourceIndexFetchedAt[trimmed] = now()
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
            errorMessage = PersistentSyncRetryCoordinator.shared.isPluginSyncEnabled
                ? sourceErrorDescription(error)
                : "拉取插件索引失败: \(Self.detailedErrorDescription(error))"
        }
    }

    /// 判断指定订阅源的内存索引缓存是否仍在 15 分钟有效期内。
    @MainActor
    public func isSourceIndexCacheFresh(for urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .healthy = sourceHealth[trimmed],
              let fetchedAt = sourceIndexFetchedAt[trimmed] else { return false }
        return now().timeIntervalSince(fetchedAt) < Self.indexCacheTTL
    }

    /// 从所有订阅源检查可更新版本（默认复用 15 分钟内存索引缓存，显式检查传 `force: true`）
    @MainActor
    public func refreshAvailableUpdates(force: Bool = false) async {
        await refreshSourceIndexes(displaysAllSources: false, force: force)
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
            await refreshAvailableUpdates(force: false)
        } else {
            publishCatalogs()
        }
    }

    /// 从所有已添加的订阅源拉取索引并合并到 remotePlugins（默认复用 15 分钟内存缓存，显式刷新传 `force: true`）
    @MainActor
    public func fetchAllSourceIndexes(force: Bool = false) async {
        await refreshSourceIndexes(displaysAllSources: true, force: force)
    }

    @MainActor
    private func refreshSourceIndexes(displaysAllSources: Bool, force: Bool) async {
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
            if (needsFollowUp || force) && !Task.isCancelled {
                await refreshSourceIndexes(displaysAllSources: displaysAllSources, force: force)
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
            await fetchSourceIndexSnapshots(sources, force: force)
        }
        sourceRefreshTask = task
        await task.value
    }

    @MainActor
    private func fetchSourceIndexSnapshots(_ sources: [String], force: Bool) async {
        let token = UUID()
        var requests: [(source: String, url: URL)] = []
        for source in sources where sourceRefreshURLs.contains(source) && sourceRefreshTokens[source] != token {
            if !force && isSourceIndexCacheFresh(for: source) {
                continue
            }
            sourceRefreshTokens[source] = token
            guard let url = URL(string: source) else {
                sourceHealth[source] = .failed(invalidSourceURLDescription)
                continue
            }
            if refreshDisplaysAllSources { sourceHealth[source] = .checking }
            requests.append((source, url))
        }
        guard !requests.isEmpty else {
            if sourceURLs.isEmpty && !refreshDisplaysAllSources {
                sourceRemotePlugins = [:]
                sourceHealth = [:]
                sourceIndexFetchedAt = [:]
                displayedSources = []
            } else if refreshDisplaysAllSources {
                displayedSources = healthySourceURLs
            }
            publishCatalogs()
            return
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
        sourceIndexFetchedAt = sourceIndexFetchedAt.filter { subscribed.contains($0.key) }
        for source in sources where sourceRefreshTokens[source] == token {
            sourceRefreshTokens.removeValue(forKey: source)
            switch results[source] {
            case .success(let index):
                sourcePluginIds[source] = Set(index.plugins.map(\.pluginId))
                updateSourceCatalog(index.plugins, sourceURL: source)
                sourceHealth[source] = .healthy(pluginCount: index.plugins.count)
                sourceIndexFetchedAt[source] = now()
            case .failure(let error):
                sourceHealth[source] = .failed(sourceErrorDescription(error))
                sourceIndexFetchedAt.removeValue(forKey: source)
            case nil:
                break
            }
        }
        if sourceURLs.isEmpty && !refreshDisplaysAllSources {
            sourceRemotePlugins = [:]
            sourceHealth = [:]
            sourceIndexFetchedAt = [:]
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
            sourceIndexFetchedAt[trimmed] = now()
            if !displayedSources.contains(trimmed) { displayedSources.append(trimmed) }
            publishCatalogs()
            return true
        } catch {
            guard sourceRefreshTokens[trimmed] == token else { return false }
            sourceHealth[trimmed] = .failed(sourceErrorDescription(error))
            sourceIndexFetchedAt.removeValue(forKey: trimmed)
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

    // MARK: - Error Description Helper

    @MainActor
    private var invalidSourceURLDescription: String {
        hasInstalledPlugins()
            ? Self.friendlySourceErrorDescription(URLError(.badURL))
            : "无效的 URL"
    }

    @MainActor
    func sourceErrorDescription(_ error: Error) -> String {
        hasInstalledPlugins()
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
