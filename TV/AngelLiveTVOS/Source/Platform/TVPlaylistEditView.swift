import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct TVPlaylistEditView: View {
    let instance: PlaylistInstance
    let focusGuide: Bool
    @State private var draft = PlaylistGuideDraft()
    @State private var committed: PlaylistInstance?
    @State private var preview: PlaylistPreview?
    @State private var reading = false
    @State private var directed = false
    @State private var guideInputID: UUID?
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

    init(instance: PlaylistInstance, focusGuide: Bool = false, onSaved: @escaping () -> Void) {
        self.focusGuide = focusGuide
        self.instance = instance
        self.onSaved = onSaved
        _name = State(initialValue: instance.name)
        _icon = State(initialValue: instance.iconURL ?? "")
        _source = State(initialValue: instance.sourceURL)
    }

    private var baseline: PlaylistInstance { committed ?? instance }
    private var address: String { source.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var changed: Bool { address != baseline.sourceURL }

    var body: some View {
        let isSaving = saveTask != nil && !reading
        TVPluginRemoteInputLayout(showingGuideInput: draft.editor != nil) {
            VStack(alignment: .leading, spacing: TVPluginLayout.actionSpacing) {
                TVPluginSectionHeader(title: "编辑播放列表")
                Group {
                    TextField("名称", text: $name).focused($focus, equals: .playlistName)
                    TextField("播放列表地址", text: $source).focused($focus, equals: .playlistURL)
                    TextField("图标地址（可选）", text: $icon).focused($focus, equals: .playlistIcon)
                }
                .disabled(isSaving || reading)
                if changed && preview == nil {
                    TVGuideAction(reading ? "正在读取…" : "读取预览", symbol: "arrow.clockwise", action: readPreview)
                        .disabled(reading || isSaving || address.isEmpty)
                }
                TVGuideSection(draft: draft, service: appViewModel.remoteInputService, toggleFocus: $focus,
                               consumedInput: { guideInputID = $0 })
                    .disabled(isSaving || reading)
                TVSourceFormError(message: message)
                TVGuideAction(isSaving ? "保存中" : "保存播放列表", symbol: "checkmark", primary: true, action: save)
                    .disabled(isSaving || reading || !draft.loaded || draft.editor != nil)
                    .focused($focus, equals: .inputAdd)
                TVGuideAction("取消", symbol: "chevron.left", action: cancel)
                    .focused($focus, equals: .inputCancel)
            }.focusSection()
        }
        .defaultFocus($focus, focusGuide ? .playlistGuide : .playlistName)
        .task {
            await draft.load(instance)
            guard !Task.isCancelled else { return }
            draft.sourceDidChange(changed, preview: preview)
            if focusGuide && !directed {
                directed = true
                await Task.yield()
                focus = .playlistGuide
            }
            await draft.observe(instance.id)
        }
        .onChange(of: address) {
            preview = nil
            draft.sourceDidChange(changed, preview: nil)
        }
        .interactiveDismissDisabled()
        .tvBackCommand(perform: cancel)
        .onDisappear { saveTask?.cancel() }
        .onChange(of: appViewModel.remoteInputService.lastEvent?.id) {
            guard saveTask == nil, draft.editor == nil,
                  let event = appViewModel.remoteInputService.lastEvent, event.id != guideInputID else { return }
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

    private func readPreview() {
        guard !reading, saveTask == nil else { return }
        reading = true
        message = nil
        let requested = address
        saveTask = Task {
            defer { reading = false; saveTask = nil }
            do {
                let value = try await PlaylistPlatformService.shared.preview(sourceURL: requested)
                guard !Task.isCancelled, address == requested else { return }
                preview = value
                draft.sourceDidChange(changed, preview: value)
            } catch {
                if !Task.isCancelled { message = PlaylistPlatformService.userMessage(for: error) }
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
                let seed: PlaylistPreview?
                if changed && preview == nil {
                    seed = try await PlaylistPlatformService.shared.preview(sourceURL: address)
                    draft.sourceDidChange(true, preview: seed)
                } else { seed = changed ? preview : nil }
                let updated: PlaylistInstance
                if !changed && name == baseline.name && icon == (baseline.iconURL ?? "") {
                    updated = baseline
                } else {
                    let reserved = await reservedPlaylistNames()
                    try Task.checkCancellation()
                    updated = try await PlaylistInstanceStore.shared.updateAsync(id: instance.id, name: name,
                        iconURL: icon, sourceURL: address, reservedNames: reserved)
                }
                if let seed { await PlaylistPlatformService.shared.seed(seed, for: updated) }
                committed = updated
                do { try await draft.save(for: updated) }
                catch {
                    message = "节目单设置保存失败。请检查账户后重试。"
                    return
                }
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
