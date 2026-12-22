import SwiftUI
import AngelLiveCore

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
        .background { TVCanvasBackground() }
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
                .font(TVTypography.panelSection)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            if service.isRunning && !service.localIPAddress.isEmpty {
                let urlString = "http://\(service.localIPAddress):\(service.port)/config"
                TVRenderedQRCode(payload: urlString, side: side)
                    .accessibilityLabel("扫码用手机输入")
                Text(verbatim: urlString)
                    .font(TVTypography.cardMeta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .tvReadableCopy(maxWidth: side, centered: true)
                    .fixedSize(horizontal: false, vertical: true)
            } else if service.isStarting {
                ProgressView("正在启动远程输入…")
                    .font(TVTypography.cardMeta)
                    .frame(width: side, height: side)
            } else {
                VStack(spacing: TVPluginLayout.actionSpacing) {
                    Text("暂时无法扫码，请检查网络连接。")
                        .font(TVTypography.cardMeta)
                        .foregroundStyle(.secondary)
                        .tvReadableCopy(maxWidth: side, centered: true)
                    Button("重试", action: service.refreshNetworkAddressIfNeeded)
                        .buttonStyle(TVPillButtonStyle(idleFill: TVSurface.cardFill))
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

struct TVSourceFormError: View {
    let message: String?

    var body: some View {
        if let message, !message.isEmpty {
            Text(message)
                .font(TVTypography.cardMeta)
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
    @FocusState private var focus: TVPluginFocus?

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
                TVPluginSectionHeader(title: "编辑直链")
                TextField("标题", text: $title)
                    .focused($focus, equals: .streamTitle)
                    .onSubmit { focus = .streamURL }
                    .disabled(isBusy)
                TextField("直链地址", text: $address)
                    .focused($focus, equals: .streamURL)
                    .onSubmit { focus = .inputAdd }
                    .disabled(isBusy)
                TVSourceFormError(message: message)
                TVOperationRow(title: isSaving ? "保存中" : "保存", symbol: "checkmark",
                    disabled: isRemoving || name.isEmpty || url.isEmpty, isLoading: isSaving,
                    isPrimary: true, action: save)
                    .focused($focus, equals: .inputAdd)
                TVOperationRow(title: isBusy ? "返回" : "取消", symbol: "chevron.left", action: cancel)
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
        .tvBackCommand(perform: cancel)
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

struct TVPluginSourceInputView: View {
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
    @FocusState private var focusedField: TVPluginFocus?

    private var trimmedURL: String { inputURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isProcessing: Bool { inputTask != nil }

    private var initialFocus: TVPluginFocus {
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
                        TVOperationRow(title: backTitle, symbol: "chevron.left", action: goBack)
                            .focused($focusedField, equals: .inputCancel)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
                .tvBackCommand(perform: goBack)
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
        TVPluginSectionHeader(title: "添加来源")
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
                .buttonStyle(TVPillButtonStyle(idleFill: selected
                    ? TVSurface.selectedFill : TVSurface.cardFill))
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
        TVOperationRow(title: isProcessing ? "正在读取来源…" : "添加", symbol: "plus",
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
        TVPluginSectionHeader(title: "添加直链")
        Text(verbatim: abbreviatedURL(url))
            .font(TVTypography.cardMeta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        TextField("标题", text: $title)
            .disabled(isProcessing)
            .focused($focusedField, equals: .streamTitle)
            .onSubmit { focusedField = .inputAdd }
        TVOperationRow(title: "保存并播放", symbol: "play.fill",
            disabled: trimmedTitle.isEmpty || isProcessing, isPrimary: true) {
                saveStream(url: url, play: true)
            }
            .focused($focusedField, equals: .inputAdd)
        TVOperationRow(title: "仅保存", symbol: "bookmark",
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
        TVPluginSectionHeader(title: "添加播放列表")
        Text("\(preview.channelCount) 个频道 · \(preview.groupCount) 个分组")
            .font(TVTypography.cardMeta)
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
        TVOperationRow(title: isProcessing ? "添加中…" : "添加", symbol: "plus",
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
