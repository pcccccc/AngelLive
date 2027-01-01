import SwiftUI
import AngelLiveCore

struct TVPlaylistEditView: View {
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
    @FocusState private var focus: TVPluginFocus?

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
                TVPluginSectionHeader(title: "编辑播放列表")
                Group {
                    TextField("名称", text: $name).focused($focus, equals: .playlistName)
                    TextField("播放列表地址", text: $source).focused($focus, equals: .playlistURL)
                    TextField("图标地址（可选）", text: $icon).focused($focus, equals: .playlistIcon)
                }
                .disabled(isSaving)
                TVSourceFormError(message: message)
                TVOperationRow(title: isSaving ? "保存中" : "保存", symbol: "checkmark",
                    isLoading: isSaving, isPrimary: true, action: save)
                    .focused($focus, equals: .inputAdd)
                TVOperationRow(title: "取消", symbol: "chevron.left", action: cancel)
                    .focused($focus, equals: .inputCancel)
            }.focusSection()
        }
        .defaultFocus($focus, .playlistName)
        .interactiveDismissDisabled()
        .tvBackCommand(perform: cancel)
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
