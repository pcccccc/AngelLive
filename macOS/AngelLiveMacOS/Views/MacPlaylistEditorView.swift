import AppKit
import SharedAssets
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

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
    let focusGuide: Bool
    @State private var draft = PlaylistGuideDraft()
    @State private var committedInstance: PlaylistInstance?

    @Environment(\.dismiss) var dismiss

    @State var sourceURL: String
    @State var name: String
    @State var iconURL: String
    @State var fetchedPreview: (source: String, preview: PlaylistPreview)?
    @State var previewError: String?
    @State var previewTask: Task<Void, Never>?
    @State var iconState: IconState = .none
    @State var isSaving = false
    @State var saveError: String?

    init(mode: Mode, focusGuide: Bool = false) {
        self.focusGuide = focusGuide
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

    var editingInstance: PlaylistInstance? {
        if let committedInstance { return committedInstance }
        if case .edit(let instance) = mode { return instance }
        return nil
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedIcon: String { iconURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedSource: String { sourceURL.trimmingCharacters(in: .whitespacesAndNewlines) }

    var preview: PlaylistPreview? {
        if case .add(let url, let preview) = mode, trimmedSource == url { return preview }
        guard let fetchedPreview, fetchedPreview.source == trimmedSource else { return nil }
        return fetchedPreview.preview
    }

    var isLoadingPreview: Bool { previewTask != nil }

    var sourceChanged: Bool {
        guard let editingInstance else { return true }
        return trimmedSource != editingInstance.sourceURL
    }

    var hasChanges: Bool {
        guard let editingInstance else { return true }
        return trimmedName != editingInstance.name
            || trimmedIcon != (editingInstance.iconURL ?? "")
            || sourceChanged
    }

    var canSave: Bool {
        !trimmedName.isEmpty && (hasChanges || draft.changed) && draft.loaded && draft.editor == nil && !isSaving && !isLoadingPreview
            && (!sourceChanged || preview != nil)
    }

    var body: some View {
        ScrollViewReader { proxy in
            settingsForm
                .task {
                    await draft.load(editingInstance)
                    guard !Task.isCancelled else { return }
                    draft.sourceDidChange(sourceChanged, preview: preview)
                    if focusGuide {
                        await Task.yield()
                        proxy.scrollTo("playlist.guide.toggle", anchor: .top)
                    }
                }
                .task(id: editingInstance?.id) {
                    if let instance = editingInstance { await draft.observe(instance.id) }
                }
        }
    }

    private var settingsForm: some View {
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

            MacGuideSection(draft: draft)
            if let saveError {
                Section {
                    PluginSourceErrorCard(title: "无法保存", message: saveError)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 640)
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .navigationTitle(editingInstance == nil ? "添加播放列表" : "编辑播放列表")
        .macSettingsPage(
            editingInstance == nil ? "添加播放列表" : "编辑播放列表",
            closeTitle: "取消",
            closeDisabled: isSaving,
            placesActionsAfterClose: true
        ) {
            MacPlaylistSaveButton(enabled: canSave, save: save)
        }
        .task(id: trimmedIcon) { await loadIcon() }
        .onChange(of: trimmedSource) { _, _ in
            cancelPreview()
            fetchedPreview = nil
            draft.sourceDidChange(sourceChanged, preview: nil)
            previewError = nil
            saveError = nil
        }
        .onDisappear(perform: cancelPreview)
    }

    var previewSummary: String {
        if isLoadingPreview { return "正在读取播放列表…" }
        if let preview { return "\(preview.channelCount) 个频道 · \(preview.groupCount) 个分组" }
        if previewError != nil { return "未能读取播放列表" }
        return "M3U 播放列表"
    }

    var iconFooter: String {
        switch iconState {
        case .failed: "图标无法加载，将使用默认图标。内容由你添加的播放列表提供。"
        case .loading: "正在加载图标…"
        default: "图标留空时使用名称首字。内容由你添加的播放列表提供。"
        }
    }

    func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
    }

    func loadPreview() {
        let source = trimmedSource
        guard sourceChanged, !source.isEmpty, preview == nil, !isLoadingPreview, !isSaving else { return }
        previewError = nil
        previewTask = Task {
            defer { if !Task.isCancelled { previewTask = nil } }
            do {
                let result = try await PlaylistPlatformService.shared.preview(sourceURL: source)
                guard !Task.isCancelled, source == trimmedSource else { return }
                fetchedPreview = (source, result)
                draft.sourceDidChange(sourceChanged, preview: result)
            } catch {
                guard !Task.isCancelled, source == trimmedSource else { return }
                previewError = PlaylistPlatformService.userMessage(for: error)
            }
        }
    }

    func loadIcon() async {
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

    func save() {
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
        let updateInstance = hasChanges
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
                if let editingInstance, !updateInstance {
                    instance = editingInstance
                } else if let editingInstance {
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
                committedInstance = instance
                do { try await draft.save(for: instance) }
                catch {
                    saveError = "节目单设置保存失败。请检查账户后重试。"
                    return
                }
                dismiss()
            } catch {
                saveError = (error as? LocalizedError)?.errorDescription ?? "无法保存播放列表。"
            }
        }
        if let editingID { Self.pendingEdits[editingID] = saveTask }
    }
}
