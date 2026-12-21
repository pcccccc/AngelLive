import SwiftUI
import AngelLiveCore

// MARK: - m3u playlists

/// 已安装插件平台的名称，播放列表不得与之重名。
@concurrent
private func reservedPlatformNames() async -> Set<String> {
    Set(LiveParseJSPlatformManager.availablePlatforms
        .filter { !PlaylistPlatformIdentity.isPlaylist($0.pluginId) }
        .map(\.displayName))
}

@concurrent
private func fetchPlaylistIconFile(_ instance: PlaylistInstance) async -> URL? {
    guard let iconURL = instance.iconURL, await PlaylistIconCache.fetch(iconURL: iconURL),
          !Task.isCancelled else { return nil }
    return PlaylistIconCache.cachedFileURL(for: instance)
}

private struct PlaylistIconFile: Equatable {
    let url: URL
    let revision: UInt
}

private struct PlaylistIconView: View {
    let name: String
    let file: PlaylistIconFile?
    var size: CGFloat = 28
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (request: Request, image: CGImage)?

    private struct Request: Equatable {
        let file: PlaylistIconFile?
        let maxPixelSize: Int
        let catalogRevision: UInt
    }

    var body: some View {
        let request = Request(
            file: file,
            maxPixelSize: Int((size * displayScale).rounded(.up)),
            catalogRevision: availability.catalogRevision
        )
        Group {
            if let loaded, loaded.request == request {
                Image(decorative: loaded.image, scale: displayScale)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Text(PlaylistIconCache.monogram(for: name))
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .tertiarySystemFill))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .accessibilityHidden(true)
        .task(id: request) {
            guard !Task.isCancelled else { return }
            guard let file = request.file else {
                loaded = nil
                return
            }
            let image = await LocalArtworkImageLoader.shared.thumbnail(
                for: file.url, maxPixelSize: request.maxPixelSize
            )
            guard !Task.isCancelled, request.catalogRevision == availability.catalogRevision else { return }
            loaded = image.map { (request, $0) }
        }
    }
}

private struct PlaylistListRow: View {
    let instance: PlaylistInstance
    let status: PlaylistRefreshStatus?

    /// 结构与插件订阅源行一致：标题 / 地址 / 状态三行。
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(instance.name)
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("m3u 播放列表 · " + pluginSourceHost(instance.sourceURL))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 5) {
                // 图标与颜色沿用插件订阅源的健康状态标签。
                Image(systemName: statusSymbol)
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
                Text(summary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var statusSymbol: String {
        if status?.lastErrorMessage != nil { return "exclamationmark.triangle" }
        return status?.channelCount == nil ? "questionmark.circle" : "checkmark.circle"
    }

    private var statusColor: Color {
        if status?.lastErrorMessage != nil { return .orange }
        return status?.channelCount == nil ? .secondary : .green
    }

    private var summary: String {
        if let error = status?.lastErrorMessage {
            return status?.fetchedAt == nil ? error : "刷新失败，正在使用上次的数据"
        }
        var parts: [String] = []
        if let count = status?.channelCount { parts.append("\(count) 个频道") }
        if let fetchedAt = status?.fetchedAt {
            parts.append(PlaylistIconCache.updatedText(fetchedAt))
        }
        return parts.isEmpty ? "尚未加载" : parts.joined(separator: " · ")
    }
}

/// 添加或编辑播放列表。添加前必须解析成功；名称必填，图标可选。
struct PlaylistEditorView: View {
    enum Mode {
        case add(sourceURL: String)
        case edit(PlaylistInstance)
    }

    private enum IconState {
        case none, loading, loaded(PlaylistIconFile), failed
    }

    let mode: Mode

    @Environment(PluginSourceManager.self) private var pluginSourceManager
    @Environment(\.dismiss) private var dismiss

    @State private var sourceURL: String
    @State private var name: String
    @State private var iconURL: String
    @State private var preview: PlaylistPreview?
    @State private var previewError: String?
    @State private var previewRequest: String?
    @State private var iconState: IconState = .none
    @State private var iconRevision: UInt = 0
    @State private var isSaving = false
    @State private var isRefreshing = false
    @State private var saveError: String?
    @State private var status: PlaylistRefreshStatus?
    @State private var actionTask: Task<Void, Never>?

    init(mode: Mode, initialPreview: PlaylistPreview? = nil) {
        self.mode = mode
        switch mode {
        case .add(let sourceURL):
            let address = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
            _sourceURL = State(initialValue: address)
            _preview = State(initialValue: initialPreview)
            _previewRequest = State(initialValue: initialPreview == nil && !address.isEmpty ? address : nil)
            _name = State(initialValue: initialPreview?.title ?? "")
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
    private var isLoadingPreview: Bool { previewRequest != nil }

    /// 编辑时只有地址变化才需要重新解析。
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
        !trimmedName.isEmpty && hasChanges && !isSaving && !isRefreshing && !isLoadingPreview
            && (!sourceChanged || preview != nil)
    }

    private var iconFile: PlaylistIconFile? {
        guard !trimmedIcon.isEmpty, case .loaded(let file) = iconState else { return nil }
        return file
    }

    var body: some View {
        Form {
            Section {
                PlaylistIconHeader(
                    name: trimmedName.isEmpty ? (preview?.title ?? "播放列表") : trimmedName,
                    iconFile: iconFile,
                    summary: previewSummary,
                    isLoading: isLoadingPreview
                )
            }

            Section {
                TextField("https://", text: $sourceURL)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(requestPreview)
                if let previewError {
                    FullUIPluginSourceErrorCard(title: "无法读取播放列表", message: previewError)
                }
                if sourceChanged, !trimmedSource.isEmpty, preview == nil, !isLoadingPreview {
                    Button(previewError == nil ? "读取预览" : "重试", systemImage: "arrow.clockwise", action: requestPreview)
                        .disabled(isSaving || isRefreshing)
                }
            } header: {
                Text("地址")
            }

            Section {
                TextField("例如:我的电视", text: $name)
                    .submitLabel(.next)
            } header: {
                Text("平台名称")
            } footer: {
                if trimmedName.isEmpty {
                    Text("必填,将显示在平台列表中。")
                }
            }

            Section {
                TextField("https://", text: $iconURL)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("图标地址(可选)")
            } footer: {
                Text(iconFooter)
            }

            if let saveError {
                Section {
                    FullUIPluginSourceErrorCard(title: "无法保存", message: saveError)
                }
            }

            if let editingInstance {
                Section {
                    Button {
                        refresh(editingInstance)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.clockwise")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(isRefreshing ? "正在刷新…" : "刷新播放列表")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if isRefreshing {
                                ProgressView()
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isRefreshing || isSaving)
                }

                Section {
                    PluginInlineRemoval(title: "删除播放列表", message: "将删除「\(editingInstance.name)」，相关收藏和观看历史将无法播放。", confirmationTitle: "删除", disabled: isSaving || isRefreshing, remove: delete)
                } footer: {
                    Text("删除后，该平台下的收藏和观看历史将无法播放。")
                }
            } else {
                Section {
                } footer: {
                    Text("内容由你添加的播放列表提供。")
                }
            }
        }
        .navigationTitle(editingInstance == nil ? "添加播放列表" : "播放列表详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editingInstance == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(editingInstance == nil ? "添加" : "保存") { save() }
                    .disabled(!canSave)
            }
        }
        .interactiveDismissDisabled(isSaving)
        .task {
            if let editingInstance {
                status = await PlaylistPlatformService.shared.status(instanceID: editingInstance.id)
            }
        }
        .task(id: previewRequest) {
            if let previewRequest { await loadPreview(for: previewRequest) }
        }
        .task(id: trimmedIcon) { await loadIcon() }
        .onChange(of: trimmedSource) { _, _ in
            previewRequest = nil
            preview = nil
            previewError = nil
        }
        .onDisappear { actionTask?.cancel() }
    }

    private var previewSummary: String {
        if isLoadingPreview { return "正在读取播放列表…" }
        if let preview { return "\(preview.channelCount) 个频道 · \(preview.groupCount) 个分组" }
        if !sourceChanged, let status, let count = status.channelCount {
            var text = "\(count) 个频道"
            if let fetchedAt = status.fetchedAt {
                text += " · " + PlaylistIconCache.updatedText(fetchedAt)
            }
            return text
        }
        if previewError != nil { return "未能读取播放列表" }
        return pluginSourceHost(trimmedSource)
    }

    private var iconFooter: String {
        switch iconState {
        case .failed: "图标无法加载，将使用默认图标。"
        case .loading: "正在加载图标…"
        default: "留空时使用名称首字作为图标。"
        }
    }

    // MARK: Actions

    private func requestPreview() {
        guard sourceChanged, !trimmedSource.isEmpty, preview == nil, !isLoadingPreview, !isSaving, !isRefreshing else { return }
        previewRequest = trimmedSource
    }

    private func loadPreview(for requestedSource: String) async {
        guard !Task.isCancelled, requestedSource == trimmedSource else { return }
        previewError = nil
        defer {
            if !Task.isCancelled, previewRequest == requestedSource { previewRequest = nil }
        }
        do {
            let loaded = try await PlaylistPlatformService.shared.preview(sourceURL: requestedSource)
            guard !Task.isCancelled, requestedSource == trimmedSource else { return }
            preview = loaded
        } catch {
            guard !Task.isCancelled, requestedSource == trimmedSource else { return }
            preview = nil
            previewError = PlaylistPlatformService.userMessage(for: error)
        }
    }

    private func loadIcon() async {
        guard !Task.isCancelled else { return }
        let requestedIcon = trimmedIcon
        guard !requestedIcon.isEmpty else {
            iconState = .none
            return
        }
        iconState = .loading
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled, requestedIcon == trimmedIcon else { return }
        let probe = PlaylistInstance(name: trimmedName, iconURL: requestedIcon, sourceURL: trimmedSource)
        let fileURL = await fetchPlaylistIconFile(probe)
        guard !Task.isCancelled, requestedIcon == trimmedIcon else { return }
        guard let fileURL else {
            iconState = .failed
            return
        }
        // The cache can replace an icon without changing its file URL.
        iconRevision &+= 1
        iconState = .loaded(PlaylistIconFile(url: fileURL, revision: iconRevision))
    }

    private func save() {
        guard canSave else { return }
        // Keep the validated preview and the submitted URL together across both awaits.
        let submitted = (name: trimmedName, icon: trimmedIcon, source: trimmedSource)
        let submittedPreview = sourceChanged ? preview : nil
        saveError = nil
        isSaving = true
        actionTask = Task {
            defer { isSaving = false }
            guard await commitPendingUninstall(), !Task.isCancelled else { return }
            let reservedNames = await reservedPlatformNames()
            guard !Task.isCancelled else { return }
            do {
                let store = PlaylistInstanceStore.shared
                let instance: PlaylistInstance
                if let editingInstance {
                    instance = try await store.updateAsync(
                        id: editingInstance.id,
                        name: submitted.name,
                        iconURL: submitted.icon,
                        sourceURL: submitted.source,
                        reservedNames: reservedNames
                    )
                } else {
                    instance = try await store.addAsync(
                        name: submitted.name,
                        iconURL: submitted.icon,
                        sourceURL: submitted.source,
                        reservedNames: reservedNames
                    )
                }
                if let submittedPreview {
                    await PlaylistPlatformService.shared.seed(submittedPreview, for: instance)
                }
                // ContentView refreshes the catalog from the store's change notification.
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {
                saveError = (error as? LocalizedError)?.errorDescription ?? "无法保存播放列表。"
            }
        }
    }

    private func refresh(_ instance: PlaylistInstance) {
        guard !isRefreshing, !isSaving else { return }
        isRefreshing = true
        actionTask = Task {
            defer { isRefreshing = false }
            guard await commitPendingUninstall(), !Task.isCancelled else { return }
            do {
                _ = try await PlaylistPlatformService.shared.refresh(instanceID: instance.id)
                guard !Task.isCancelled else { return }
                saveError = nil
            } catch {
                guard !Task.isCancelled else { return }
                saveError = PlaylistPlatformService.userMessage(for: error)
            }
            let loaded = await PlaylistPlatformService.shared.status(instanceID: instance.id)
            guard !Task.isCancelled else { return }
            status = loaded
        }
    }

    private func delete() {
        guard let editingInstance, !isSaving, !isRefreshing else { return }
        isSaving = true
        actionTask = Task {
            defer { isSaving = false }
            guard await commitPendingUninstall(), !Task.isCancelled else { return }
            do {
                try await PlaylistInstanceStore.shared.removeAsync(id: editingInstance.id)
                await PlaylistPlatformService.shared.removeCache(instanceID: editingInstance.id)
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {
                saveError = (error as? LocalizedError)?.errorDescription ?? "无法删除播放列表。"
            }
        }
    }

    private func commitPendingUninstall() async -> Bool {
        guard await pluginSourceManager.commitPendingUninstallAsync() else {
            if !Task.isCancelled { saveError = pluginSourceManager.errorMessage ?? "未能完成之前的卸载，请重试。" }
            return false
        }
        return true
    }
}

private struct PlaylistIconHeader: View {
    let name: String
    let iconFile: PlaylistIconFile?
    let summary: String
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 12) {
            PlaylistIconView(name: name, file: iconFile, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if isLoading {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
