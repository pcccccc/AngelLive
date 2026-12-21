import AppKit
import SharedAssets
import SwiftUI
import AngelLiveCore

struct MacPluginSourcesView: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginAvailabilityService.self) private var availability
    let reloadCatalog: () async -> Void
    let commitPending: () async -> Bool
    @State private var playlists = PlaylistInstanceStore.shared.all()
    @State private var statuses: [UUID: PlaylistRefreshStatus] = [:]
    @State private var editingPlaylist: PlaylistInstance?
    @State private var editingBookmark: StreamBookmark?
    @State private var localError: String?

    var body: some View {
        let bookmarks = StreamBookmarkService.shared.bookmarks
        // 编辑器保存时先发布实例变更，随后才用新预览填充缓存。
        let visiblePlaylists = editingPlaylist == nil ? playlists : []
        VStack(alignment: .leading, spacing: 16) {
            Text("来源").font(.headline)
            if let localError { MacPluginFailureCard(title: "操作未完成", message: localError) }
            if manager.sourceURLs.isEmpty && playlists.isEmpty && bookmarks.isEmpty {
                MacPluginEmptyState(title: "还没有来源", message: "点加号添加直链、播放列表或订阅源。",
                                    icon: .link, tone: .accent)
                    .frame(height: 180)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: MacPluginLayout.sectionSpacing) {
                        if !manager.sourceURLs.isEmpty {
                            VStack(alignment: .leading, spacing: MacPluginLayout.titleGap) {
                                Text("插件订阅源").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                ForEach(manager.sourceURLs, id: \.self) { url in
                                    MacPluginSourceRow(
                                        url: url, health: manager.health(for: url),
                                        disabled: manager.isManagementBusy,
                                        refresh: { Task { _ = await manager.refreshSource(url) } },
                                        remove: { removeSource(url, associatedPlugins: $0) }
                                    )
                                }
                            }
                        }
                        if !playlists.isEmpty {
                            VStack(alignment: .leading, spacing: MacPluginLayout.titleGap) {
                                Text("播放列表").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                ForEach(playlists) { instance in
                                    MacEditableSourceRow(
                                        kind: "播放列表", name: instance.name,
                                        address: URL(string: instance.sourceURL)?.host() ?? instance.sourceURL,
                                        status: statuses[instance.id],
                                        refresh: { refreshPlaylist(instance) },
                                        edit: { editingPlaylist = instance },
                                        remove: { deletePlaylist(instance) }
                                    ) {
                                        MacPlaylistIcon(instance: instance, size: 24)
                                    }
                                }
                            }
                        }
                        if !bookmarks.isEmpty {
                            VStack(alignment: .leading, spacing: MacPluginLayout.titleGap) {
                                Text(DirectStreamPlatformIdentity.displayName)
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                ForEach(bookmarks) { bookmark in
                                    MacEditableSourceRow(
                                        kind: "直链", name: bookmark.title, address: bookmark.url,
                                        edit: { editingBookmark = bookmark },
                                        remove: { deleteBookmark(bookmark) }
                                    ) {
                                        Image(systemName: MacPlatformIconProvider.directStreamSymbol)
                                            .foregroundStyle(.secondary).frame(width: 24, height: 24)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
                Text("右键来源可以刷新、编辑或删除。删除订阅源时可以选择是否卸载关联插件。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .task {
            let store = PlaylistInstanceStore.shared
            await store.warmUp()
            guard !Task.isCancelled else { return }
            playlists = store.all()
        }
        .task(id: visiblePlaylists) {
            for instance in visiblePlaylists {
                let status = await PlaylistPlatformService.shared.status(instanceID: instance.id)
                guard !Task.isCancelled else { return }
                statuses[instance.id] = status
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            playlists = PlaylistInstanceStore.shared.all()
        }
        .sheet(item: $editingPlaylist) { instance in
            NavigationStack { MacPlaylistEditorView(mode: .edit(instance)) }
                .macSettingsSheetPresentation()
                .frame(minWidth: 460, idealWidth: 520, minHeight: 360, idealHeight: 440)
        }
        .sheet(item: $editingBookmark) { bookmark in
            MacEditBookmarkSheet(bookmark: bookmark)
        }
    }

    private func deleteBookmark(_ bookmark: StreamBookmark) {
        Task {
            guard await commitPending(), let latest = StreamBookmarkService.shared.bookmark(id: bookmark.id) else { return }
            await StreamBookmarkService.shared.remove(latest)
        }
    }

    private func removeSource(_ url: String, associatedPlugins: Bool) {
        guard !manager.isManagementBusy else { return }
        Task {
            guard await commitPending(), !manager.isManagementBusy else { return }
            if associatedPlugins { await manager.removeSourceAndAssociatedPlugins(url) }
            else { manager.removeSource(url) }
            await availability.refresh()
            await reloadCatalog()
        }
    }

    private func refreshPlaylist(_ instance: PlaylistInstance) {
        localError = nil
        Task {
            do { _ = try await PlaylistPlatformService.shared.refresh(instanceID: instance.id) }
            catch { localError = PlaylistPlatformService.userMessage(for: error) }
            statuses[instance.id] = await PlaylistPlatformService.shared.status(instanceID: instance.id)
        }
    }

    private func deletePlaylist(_ instance: PlaylistInstance) {
        Task {
            guard await commitPending() else { return }
            localError = nil
            do {
                try await PlaylistInstanceStore.shared.removeAsync(id: instance.id)
                await PlaylistPlatformService.shared.removeCache(instanceID: instance.id)
            } catch { localError = (error as? LocalizedError)?.errorDescription ?? "无法删除播放列表。" }
        }
    }
}

private struct MacPluginSourceRow: View {
    let url: String
    let health: PluginSourceHealth
    let disabled: Bool
    let refresh: () -> Void
    let remove: (Bool) -> Void
    @State private var confirmingRemoval = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "link").foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(URL(string: url)?.host() ?? url).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                MacPluginSourceHealthText(health: health)
            }
            Spacer(minLength: 0)
            if health.isFailed {
                Button("重试", action: refresh).buttonStyle(.borderless).foregroundStyle(.red)
            }
            Menu {
                Button("刷新", action: refresh)
                Button("拷贝来源地址") { copyAddress() }
                Divider()
                Button("删除…", role: .destructive) { confirmingRemoval = true }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("来源操作")
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .help(url)
        .contextMenu {
            Button("刷新来源", action: refresh)
            Button("拷贝来源地址") { copyAddress() }
            Divider()
            Button("删除来源…", role: .destructive) { confirmingRemoval = true }
        }
        .disabled(disabled)
        .confirmationDialog("删除这个来源？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("仅删除来源", role: .destructive) { remove(false) }
            Button("删除来源并卸载关联插件", role: .destructive) { remove(true) }
            Button("取消", role: .cancel) {}
        } message: { Text("删除后停止检查这个来源。你可以选择保留已经安装的插件。") }
    }

    private func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }
}

private struct MacEditableSourceRow<Icon: View>: View {
    let kind: String
    let name: String
    let address: String
    var status: PlaylistRefreshStatus? = nil
    var refresh: (() -> Void)? = nil
    let edit: () -> Void
    let remove: () -> Void
    @ViewBuilder let icon: () -> Icon
    @State private var confirmingRemoval = false

    var body: some View {
        HStack(spacing: 10) {
            icon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).fontWeight(.medium).lineLimit(1)
                Text(verbatim: address)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let error = status?.lastErrorMessage {
                    Label(SupportDiagnosticSanitizer.text(error), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.red).lineLimit(1)
                } else if let count = status?.channelCount {
                    Text("正常 · \(count) 个频道").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("编辑…", action: edit)
                if let refresh { Button("刷新", action: refresh) }
                Divider()
                Button("删除…", role: .destructive) { confirmingRemoval = true }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(name)的\(kind)操作")
        }
        .padding(.vertical, 7).contentShape(Rectangle())
        .contextMenu {
            Button("编辑\(kind)…", action: edit)
            if let refresh { Button("刷新\(kind)", action: refresh) }
            Divider()
            Button("删除\(kind)…", role: .destructive) { confirmingRemoval = true }
        }
        .confirmationDialog("删除\(kind)？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("删除“\(name)”", role: .destructive, action: remove)
            Button("取消", role: .cancel) {}
        } message: { Text("删除后，关联的收藏和观看历史可能无法播放。") }
    }
}

private struct MacPluginSourceHealthText: View {
    let health: PluginSourceHealth
    var body: some View {
        HStack(spacing: 5) {
            switch health {
            case .unknown: Text("尚未检查").foregroundStyle(.secondary)
            case .checking:
                ProgressView().controlSize(.mini)
                Text("检查中").foregroundStyle(.secondary)
            case .healthy(let count): Text("正常 · \(count) 个插件").foregroundStyle(.secondary)
            case .failed(let reason):
                Label(SupportDiagnosticSanitizer.text(reason), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).help(SupportDiagnosticSanitizer.text(reason))
            }
        }
        .font(.caption).lineLimit(1).truncationMode(.middle)
    }
}

struct MacPluginAddSourceView: View {
    private struct PlaylistDraft: Identifiable {
        let id = UUID()
        let url: String
        let preview: PlaylistPreview
    }

    private enum Field { case input, title }

    @Environment(PluginSourceManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    var onPluginSourcesAdded: (([String]) async -> Void)?
    @State private var input = ""
    @State private var selectedMode: UnifiedSourceInputMode = .auto
    @State private var directURL: String?
    @State private var title = ""
    @State private var playlist: PlaylistDraft?
    @State private var operation: Task<Void, Never>?
    @State private var localError: String?
    @FocusState private var focusedField: Field?

    private var isAdding: Bool { operation != nil }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let directURL {
                directStreamConfirmation(url: directURL)
            } else {
                sourceInput
            }
        }
        .controlSize(.regular)
        .padding(16)
        .frame(minWidth: 350, idealWidth: 460, maxWidth: 520)
        .onDisappear { operation?.cancel() }
        .sheet(item: $playlist, onDismiss: { dismiss() }) { draft in
            NavigationStack {
                MacPlaylistEditorView(mode: .add(sourceURL: draft.url, preview: draft.preview))
            }
            .macSettingsSheetPresentation()
            .frame(minWidth: 460, idealWidth: 520, minHeight: 360, idealHeight: 440)
        }
    }

    @ViewBuilder
    private var sourceInput: some View {
        Text("添加来源").font(.headline)
        Text("也可以输入订阅口令。添加订阅源后，你可以选择要安装的插件。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Picker("来源类型", selection: $selectedMode) {
            Text("自动识别").tag(UnifiedSourceInputMode.auto)
            Text("直链").tag(UnifiedSourceInputMode.directStream)
            Text("播放列表").tag(UnifiedSourceInputMode.playlist)
            Text("订阅源").tag(UnifiedSourceInputMode.pluginSource)
        }
        .pickerStyle(.segmented).controlSize(.small).labelsHidden()
        .disabled(isAdding)
        .onChange(of: selectedMode) { _, _ in localError = nil }
        TextField("支持直播流链接（m3u8 / flv）、M3U 播放列表或订阅源", text: $input)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("来源地址或订阅口令")
            .focused($focusedField, equals: .input)
            .onAppear { focusedField = .input }
            .onChange(of: input) { _, _ in localError = nil }
            .onSubmit(add)
            .disabled(isAdding)
        if let localError {
            Label(SupportDiagnosticSanitizer.text(localError), systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            if isAdding {
                ProgressView("正在读取来源…").controlSize(.small)
            }
            Spacer()
            Button("取消") {
                operation?.cancel()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button(localError == nil ? "添加" : "重试", action: add)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAdding || manager.isManagementBusy)
        }
    }

    @ViewBuilder
    private func directStreamConfirmation(url: String) -> some View {
        Text("添加直链").font(.headline)
        LabeledContent("名称") {
            TextField("名称", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .title)
                .onAppear { focusedField = .title }
                .disabled(isAdding)
        }
        Text(verbatim: url)
            .font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        HStack {
            Button("返回") { directURL = nil }
                .keyboardShortcut(.cancelAction)
                .disabled(isAdding)
            Spacer()
            Button("仅添加到我的直链") { save(url: url, play: false) }
                .disabled(trimmedTitle.isEmpty || isAdding)
            Button("保存并播放") { save(url: url, play: true) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedTitle.isEmpty || isAdding)
        }
    }

    private func add() {
        guard !isAdding, !manager.isManagementBusy else { return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { localError = "请先输入来源地址或订阅口令。"; return }
        localError = nil
        operation = Task {
            defer { operation = nil }
            let classifier = UnifiedSourceInputClassifier(pluginSourceManager: manager)
            let result = await classifier.resolve(value, mode: selectedMode)
            guard !Task.isCancelled else { return }
            switch result {
            case .directStream(let url, let suggestedTitle):
                title = suggestedTitle
                directURL = url
            case .playlist(let url, let preview):
                playlist = PlaylistDraft(url: url, preview: preview)
            case .pluginSources(let urls):
                await manager.refreshCatalogFromLoadedSources(displaysAllSources: true)
                guard !Task.isCancelled else { return }
                await onPluginSourcesAdded?(urls)
                guard !Task.isCancelled else { return }
                dismiss()
            case .failure(let message):
                localError = message
                focusedField = .input
            }
        }
    }

    private func save(url: String, play: Bool) {
        guard !isAdding, !trimmedTitle.isEmpty else { return }
        operation = Task {
            defer { operation = nil }
            guard !Task.isCancelled else { return }
            let bookmark = await StreamBookmarkService.shared.addOrUpdate(title: trimmedTitle, url: url)
            guard !Task.isCancelled else { return }
            dismiss()
            if play {
                let room = LiveModel.directStream(from: bookmark)
                MacPlayerCategoryHandoff.shared.register(nil, for: room)
                openWindow(value: room)
            }
        }
    }
}

struct MacEditBookmarkSheet: View {
    let bookmark: StreamBookmark
    @Environment(PluginSourceManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var url: String
    @State private var isSaving = false
    @State private var saveError: String?

    init(bookmark: StreamBookmark) {
        self.bookmark = bookmark
        _title = State(initialValue: bookmark.title)
        _url = State(initialValue: bookmark.url)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        !isSaving && !trimmedTitle.isEmpty && !trimmedURL.isEmpty
            && (trimmedTitle != bookmark.title || trimmedURL != bookmark.url)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $title)
                        .textFieldStyle(.roundedBorder)
                    TextField("地址", text: $url)
                        .textFieldStyle(.roundedBorder)
                }
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)
            .onChange(of: title) { _, _ in saveError = nil }
            .onChange(of: url) { _, _ in saveError = nil }
            .macSettingsPage("编辑直链", closeTitle: "取消", closeDisabled: isSaving, placesActionsAfterClose: true) {
                if isSaving { ProgressView("正在保存").labelsHidden().controlSize(.small) }
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .macSettingsSheetPresentation()
        .interactiveDismissDisabled(isSaving)
        .frame(minWidth: 480, minHeight: 220)
    }

    private func save() {
        guard canSave else { return }
        let name = trimmedTitle
        let address = trimmedURL
        isSaving = true
        saveError = nil
        Task {
            defer { isSaving = false }
            let classifier = UnifiedSourceInputClassifier(pluginSourceManager: manager)
            guard case .directStream(let validatedURL, _) = await classifier.resolve(address, mode: .directStream) else {
                saveError = "请输入有效的直播流链接。"
                return
            }
            let service = StreamBookmarkService.shared
            guard var latest = service.bookmark(id: bookmark.id) else {
                saveError = "这条直链已被删除。"
                return
            }
            guard !service.currentBookmarksSnapshot().contains(where: {
                $0.id != latest.id && $0.url.trimmingCharacters(in: .whitespacesAndNewlines) == validatedURL
            }) else {
                saveError = "该地址已保存在“我的直链”中，请使用其他地址。"
                return
            }
            latest.title = name
            latest.url = validatedURL
            await service.update(latest)
            dismiss()
        }
    }
}

struct MacPlaylistIcon: View {
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.displayScale) private var displayScale
    let instance: PlaylistInstance?
    var name: String? = nil
    var previewIconURL: String? = nil
    let size: CGFloat

    var body: some View {
        Group {
            if let image = MacPlatformIconProvider.playlistIcon(
                for: instance?.iconURL ?? previewIconURL, catalogRevision: availability.catalogRevision,
                pixelSize: max(1, Int(ceil(size * displayScale)))
            ) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Text(PlaylistIconCache.monogram(for: name ?? instance?.name ?? ""))
                    .font(.system(size: size * 0.75, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}
