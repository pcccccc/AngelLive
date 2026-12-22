import SwiftUI
import Combine
import AngelLiveCore

struct TVPluginSourcesDrawer: View {
    let manager: PluginSourceManager
    let isPreview: Bool
    let onClose: () -> Void
    let refreshAll: () -> Void
    let refreshCatalog: @MainActor () async -> Void
    let refreshAfterMutation: @MainActor () async -> Void
    let commitUninstall: @MainActor () async -> Void

    @Environment(AppState.self) private var appViewModel
    @State private var selectedSource: TVSourceSelection?
    @State private var selectedPlaylist: PlaylistInstance?
    @State private var selectedStream: StreamBookmark?
    @State private var showAddSource = false
    @State private var playlists: [PlaylistInstance] = []
    @Namespace private var focusScope
    @FocusState private var focus: TVPluginFocus?
    @State private var savedFocus: TVPluginFocus?
    private let rowFocusInset: CGFloat = 12

    private var bookmarks: [StreamBookmark] {
        isPreview ? [] : appViewModel.bookmarkService.bookmarks
    }

    private var drawerIsVisible: Bool {
        selectedSource == nil && selectedPlaylist == nil && selectedStream == nil && !showAddSource
    }

    private var initialFocus: TVPluginFocus {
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
        .tvBackCommand(enabled: drawerIsVisible, perform: onClose)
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
            TVSourceDetailView(sourceURL: selection.id, manager: manager,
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
            TVPluginSourceInputView(onAdded: refreshCatalog)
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

    private func control(_ title: String, symbol: String, target: TVPluginFocus,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(TVTypography.panelSection)
                .frame(width: TVLayout.minControlSize, height: TVLayout.minControlSize)
        }
        .modifier(TVPlayerControlButtonModifier(isFocused: focus == target, shape: .circle))
        .focused($focus, equals: target)
        .accessibilityLabel(title)
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(TVTypography.groupHeader)
                .foregroundStyle(TVSurface.groupHeader)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func emptyGroup(_ message: String) -> some View {
        Text(message)
            .font(TVTypography.cardMeta)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func sourceRow(_ url: String) -> some View {
        let health = manager.health(for: url)
        let status = sourceStatus(health)
        if isPreview {
            rowLabel(title: "示例订阅源", status: status, address: "本地示例目录",
                failed: health.isFailed, isFocused: false)
                .tvRowSurface(isFocused: false, cornerRadius: 18)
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
        let muted = isFocused ? TVSurface.focusForeground.opacity(0.68) : .white.opacity(0.68)
        let failure = isFocused ? TVPluginStatusColor.focusedFailure : TVPluginStatusColor.failure
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(TVTypography.cardTitle)
                .truncationMode(.middle)
            HStack(spacing: 0) {
                Text(status)
                    .foregroundStyle(failed ? failure : muted)
                    .layoutPriority(1)
                Text(verbatim: " · \(address)")
                    .foregroundStyle(muted)
                    .truncationMode(.middle)
            }
            .font(TVTypography.cardMeta)
            .monospacedDigit()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }

    private func openSource(_ url: String) {
        savedFocus = .source(url)
        selectedSource = TVSourceSelection(id: url)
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
func abbreviatedURL(_ value: String) -> String {
    guard let url = URL(string: value), let scheme = url.scheme, let host = url.host(), !host.isEmpty else {
        return "地址已隐藏"
    }
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host)\(port)/…"
}

private struct TVSourceSelection: Identifiable { let id: String }

private struct TVSourceDetailView: View {
    let sourceURL: String
    let manager: PluginSourceManager
    let refreshAfterMutation: @MainActor () async -> Void
    let commitUninstall: @MainActor () async -> Void
    let onClose: () -> Void
    @FocusState private var focus: TVPluginFocus?
    @State private var isRefreshing = false
    @State private var isRemoving = false
    var body: some View {
        TVDualColumnLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.infoSpacing) {
                Image(systemName: "link").font(.system(size: 72)).foregroundStyle(.secondary)
                Text(URL(string: sourceURL)?.host() ?? "订阅源").font(TVTypography.panelTitle).lineLimit(1)
                Text(verbatim: abbreviatedURL(sourceURL)).font(TVTypography.body).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).tvReadableCopy()
                if case .failed(let reason) = manager.health(for: sourceURL) {
                    Text(TVPluginStatus.failureReason(reason)).font(TVTypography.body)
                        .foregroundStyle(TVPluginLayout.failure).tvReadableCopy()
                }
                Text("删除来源时可保留插件，或同时卸载仅由此来源提供的插件。")
                    .font(TVTypography.body).foregroundStyle(.secondary).tvReadableCopy()
            }
        } right: {
            VStack(spacing: TVPluginLayout.actionSpacing) {
                TVOperationRow(title: isRefreshing ? "刷新中" : "刷新订阅源", symbol: "arrow.clockwise",
                    disabled: manager.isManagementBusy || isRefreshing || isRemoving) {
                        isRefreshing = true
                        Task {
                            _ = await manager.refreshSource(sourceURL)
                            await refreshAfterMutation()
                            isRefreshing = false
                        }
                    }.focused($focus, equals: .sourceRefresh)
                TVOperationRow(title: "返回", symbol: "chevron.left", action: onClose)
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
        .tvBackCommand(perform: onClose)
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
    @FocusState private var focus: TVPluginFocus?

    var body: some View {
        TVDualColumnLayout {
            VStack(alignment: .leading, spacing: TVPluginLayout.infoSpacing) {
                Image(systemName: "list.and.film").font(.system(size: 72)).foregroundStyle(.secondary)
                Text(instance.name).font(TVTypography.panelTitle).lineLimit(1)
                Text(verbatim: abbreviatedURL(instance.sourceURL)).font(TVTypography.body).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).tvReadableCopy()
                if let count = status?.channelCount {
                    Text("\(count) 个频道").font(TVTypography.body).foregroundStyle(.secondary).monospacedDigit()
                }
                if let error = message ?? status?.lastErrorMessage {
                    Text(TVPluginStatus.failureReason(error)).font(TVTypography.body)
                        .foregroundStyle(TVPluginLayout.failure).tvReadableCopy()
                }
            }
        } right: {
            VStack(spacing: TVPluginLayout.actionSpacing) {
                TVOperationRow(title: isRefreshing ? "正在刷新" : "刷新播放列表", symbol: "arrow.clockwise",
                    disabled: isRefreshing || isRemoving, action: refresh)
                    .focused($focus, equals: .sourceRefresh)
                TVOperationRow(title: "编辑播放列表", symbol: "pencil", disabled: isRefreshing || isRemoving) { isEditing = true }
                    .focused($focus, equals: .sourceEdit)
                TVOperationRow(title: "返回", symbol: "chevron.left", action: onClose)
                    .focused($focus, equals: .sourceBack)
                TVPluginConfirmRow(title: "删除播放列表", symbol: "trash", confirmation: "再按一次删除",
                    destructive: true, disabled: isRefreshing || isRemoving, action: remove)
                    .focused($focus, equals: .sourceDelete)
                    .padding(.top, TVPluginLayout.destructiveSpacing)
            }.focusSection()
        }
        .defaultFocus($focus, .sourceRefresh)
        .interactiveDismissDisabled()
        .tvBackCommand(enabled: !isEditing, perform: onClose)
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
