import SwiftUI
import SharedAssets
import AngelLiveCore

private extension View {
    @ViewBuilder
    func pluginSourceScrollSwipeContainer() -> some View {
        if #available(iOS 27.0, *) {
            self.swipeActionsContainer()
        } else {
            self
        }
    }

    @ViewBuilder
    func pluginSourceRowSwipeDelete(
        isEnabled: Bool,
        onSwipePresentationChanged: @escaping (Bool) -> Void,
        onRequestDelete: @escaping () -> Void
    ) -> some View {
        if #available(iOS 27.0, *) {
            self.swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if isEnabled {
                    Button(action: onRequestDelete) {
                        Label("删除", systemImage: "trash")
                    }
                    .tint(.red)
                }
            } onPresentationChanged: { isPresented in
                onSwipePresentationChanged(isPresented)
            }
        } else {
            PluginSourceLegacySwipeRow(
                isEnabled: isEnabled,
                onSwipePresentationChanged: onSwipePresentationChanged,
                onRequestDelete: onRequestDelete
            ) {
                self
            }
        }
    }
}

private struct PluginSourceLegacySwipeRow<Content: View>: View {
    let isEnabled: Bool
    let onSwipePresentationChanged: (Bool) -> Void
    let onRequestDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var offsetX: CGFloat = 0
    @State private var isRevealed = false
    private let revealWidth: CGFloat = 76

    var body: some View {
        ZStack(alignment: .trailing) {
            if isEnabled && (isRevealed || offsetX < -2) {
                Button {
                    withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
                        offsetX = 0
                        isRevealed = false
                    }
                    onSwipePresentationChanged(false)
                    onRequestDelete()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Color.red, in: .circle)
                        Text("删除")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: revealWidth)
                }
                .buttonStyle(PluginPressButtonStyle())
            }

            content()
                .offset(x: isEnabled ? offsetX : 0)
                .gesture(
                    DragGesture(minimumDistance: 20)
                        .onChanged { value in
                            guard isEnabled, abs(value.translation.width) > abs(value.translation.height) else { return }
                            let base: CGFloat = isRevealed ? -revealWidth : 0
                            offsetX = min(0, max(-revealWidth - 18, base + value.translation.width))
                        }
                        .onEnded { value in
                            guard isEnabled else { return }
                            let shouldOpen = (isRevealed ? -revealWidth : 0) + value.predictedEndTranslation.width < -revealWidth * 0.45
                            let changed = shouldOpen != isRevealed
                            withAnimation(.snappy(duration: 0.22, extraBounce: 0)) {
                                isRevealed = shouldOpen
                                offsetX = shouldOpen ? -revealWidth : 0
                            }
                            if changed { onSwipePresentationChanged(shouldOpen) }
                        }
                )
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled, isRevealed || offsetX != 0 {
                offsetX = 0
                isRevealed = false
                onSwipePresentationChanged(false)
            }
        }
    }
}

struct PluginSourceListView: View {
    let onPlayDirectStream: (LiveModel) -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PluginSourceManager.self) private var manager
    @Environment(PluginAvailabilityService.self) private var availability
    @Environment(\.dismiss) private var dismiss
    @State private var showAdd = false
    @State private var playlists = PlaylistInstanceStore.shared.all()
    @State private var statuses: [UUID: PlaylistRefreshStatus] = [:]
    @State private var confirmingSourceURL: String?
    @State private var pendingExpandSourceURL: String?
    @State private var swipedSourceURLs: Set<String> = []
    @State private var selectedSourceURL: String?
    @State private var editingPlaylist: PlaylistInstance?
    @State private var editingBookmark: StreamBookmark?
    @State private var expandConfirmationTask: Task<Void, Never>?
    @State private var addedURLs: [String]?
    @State private var removalOperation = PluginSourceRemovalOperation()
    @State private var warningFeedbackTrigger = 0
    @State private var successFeedbackTrigger = 0
    @State private var errorFeedbackTrigger = 0

    private var expandAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.26, extraBounce: 0)
    }
    private var cancelAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.22, extraBounce: 0)
    }
    private var deleteAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .snappy(duration: 0.28, extraBounce: 0)
    }

    var body: some View {
        let bookmarks = StreamBookmarkService.shared.bookmarks
        ScrollView {
            VStack(alignment: .leading, spacing: PluginManagementLayout.sectionSpacing) {
                if manager.sourceURLs.isEmpty && playlists.isEmpty && bookmarks.isEmpty {
                    PluginManagementEmptyState(title: "暂无来源", message: "可添加直播流链接、M3U 播放列表或订阅源。", icon: .link)
                } else {
                    if !manager.sourceURLs.isEmpty { sourcesSection }
                    if !playlists.isEmpty { playlistsSection }
                    if !bookmarks.isEmpty { directStreamsSection(bookmarks) }
                }

                if let error = manager.errorMessage, confirmingSourceURL == nil {
                    groupedCard {
                        IOSPluginSourceErrorCard(title: "操作未完成", message: error)
                            .padding(.horizontal, PluginManagementLayout.contentInset)
                            .padding(.vertical, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PluginManagementLayout.cardBackground)
                    }
                }
            }
            .padding(.horizontal, PluginManagementLayout.pageInset)
            .padding(.top, PluginManagementLayout.itemSpacing)
            .padding(.bottom, 24)
            .animation(removalOperation.isRemoving ? deleteAnimation : nil, value: manager.sourceURLs)
        }
        .pluginSourceScrollSwipeContainer()
        .background(PluginManagementLayout.pageBackground.ignoresSafeArea())
        .navigationTitle("来源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    KubaiMenuTemplateImages.shared.image(.plus, strokeWidth: 2.2, displayScale: displayScale)
                }
                .accessibilityLabel("添加来源")
                .accessibilityIdentifier("plugins.addSource")
                .disabled(manager.isManagementBusy || removalOperation.isRemoving)
            }
        }
        .sourceAddSheet(isPresented: $showAdd, onPlayDirectStream: onPlayDirectStream) { urls in
            addedURLs = urls
        }
        .sheet(item: $editingBookmark) { bookmark in
            NavigationStack { DirectStreamEditorView(bookmark: bookmark) }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .navigationDestination(item: $addedURLs) { urls in
            PluginManagementView(entry: .sources(urls), onPlayDirectStream: onPlayDirectStream)
        }
        .navigationDestination(item: $selectedSourceURL) { url in PluginSourceDetailView(sourceURL: url) }
        .navigationDestination(item: $editingPlaylist) { instance in PlaylistEditorView(mode: .edit(instance)) }
        .sensoryFeedback(.warning, trigger: warningFeedbackTrigger)
        .sensoryFeedback(.success, trigger: successFeedbackTrigger)
        .sensoryFeedback(.error, trigger: errorFeedbackTrigger)
        .task(id: showAdd ? nil : playlists.map(\.id)) {
            guard !showAdd else { return }
            var result: [UUID: PlaylistRefreshStatus] = [:]
            for instance in playlists {
                guard !Task.isCancelled else { return }
                result[instance.id] = await PlaylistPlatformService.shared.status(instanceID: instance.id)
            }
            guard !Task.isCancelled else { return }
            statuses = result
        }
        .onReceive(NotificationCenter.default.publisher(for: .playlistInstancesDidChange)) { _ in
            playlists = PlaylistInstanceStore.shared.all()
        }
        .onChange(of: manager.sourceURLs) { _, urls in
            if let current = confirmingSourceURL, !urls.contains(current) {
                confirmingSourceURL = nil
            }
        }
        .onDisappear {
            expandConfirmationTask?.cancel()
            expandConfirmationTask = nil
            removalOperation.cancel()
        }
    }

    @ViewBuilder
    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PluginManagementSectionHeading(title: "插件来源", subtitleCount: manager.sourceURLs.count)
            groupedCard {
                VStack(spacing: 0) {
                    let urls = manager.sourceURLs
                    ForEach(urls, id: \.self) { url in
                        sourceItemRow(url: url, isLast: url == urls.last)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity,
                                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                                    )
                            )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sourceItemRow(url: String, isLast: Bool) -> some View {
        let isConfirming = confirmingSourceURL == url
        let swipeEnabled = !isConfirming && !manager.isManagementBusy && !removalOperation.isRemoving

        VStack(spacing: 0) {
            Button {
                guard !isConfirming else { return }
                if confirmingSourceURL != nil {
                    withAnimation(cancelAnimation) {
                        confirmingSourceURL = nil
                    }
                }
                selectedSourceURL = url
            } label: {
                HStack(spacing: PluginManagementLayout.iconTextSpacing) {
                    PluginSourceRow(sourceURL: url, health: manager.health(for: url))
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .opacity(isConfirming ? 0 : 1)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, PluginManagementLayout.contentInset)
                .padding(.vertical, PluginManagementLayout.itemSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PluginSourceGroupedRowButtonStyle(isInteractive: !isConfirming))
            .background(PluginManagementLayout.cardBackground)
            .pluginSourceRowSwipeDelete(
                isEnabled: swipeEnabled,
                onSwipePresentationChanged: { isPresented in
                    if isPresented {
                        swipedSourceURLs.insert(url)
                        expandConfirmationTask?.cancel()
                        pendingExpandSourceURL = nil
                        if let active = confirmingSourceURL, active != url {
                            withAnimation(cancelAnimation) {
                                confirmingSourceURL = nil
                            }
                        }
                    } else {
                        swipedSourceURLs.remove(url)
                        if pendingExpandSourceURL == url {
                            pendingExpandSourceURL = nil
                            expandConfirmationTask?.cancel()
                            if manager.sourceURLs.contains(url) {
                                withAnimation(expandAnimation) {
                                    confirmingSourceURL = url
                                }
                            }
                        }
                    }
                },
                onRequestDelete: {
                    requestInlineConfirmation(for: url, waitsForSwipeReset: true)
                }
            )
            .contextMenu {
                Button("查看详情", systemImage: "info.circle") {
                    if confirmingSourceURL != nil {
                        withAnimation(cancelAnimation) { confirmingSourceURL = nil }
                    }
                    selectedSourceURL = url
                }
                Button("删除来源", systemImage: "trash", role: .destructive) {
                    requestInlineConfirmation(for: url, waitsForSwipeReset: false)
                }
                .disabled(manager.isManagementBusy || removalOperation.isRemoving)
            }
            .accessibilityAction(named: Text("删除来源")) {
                requestInlineConfirmation(for: url, waitsForSwipeReset: false)
            }

            AccordionRevealLayout(progress: isConfirming ? 1 : 0) {
                PluginSourceRemovalPanel(
                    isActive: isConfirming,
                    isRemoving: removalOperation.isRemoving && isConfirming && manager.sourceURLs.contains(url),
                    errorMessage: isConfirming ? manager.errorMessage : nil,
                    onCancel: {
                        cancelInlineConfirmation(for: url)
                    },
                    onConfirmDelete: { removeExclusivePlugins in
                        confirmDeleteSource(url, includesPlugins: removeExclusivePlugins)
                    }
                )
            }
            .clipped()
            .opacity(isConfirming ? 1 : 0)
            .allowsHitTesting(isConfirming)
            .accessibilityHidden(!isConfirming)
            .background(PluginManagementLayout.cardBackground)

            if !isLast {
                rowSeparator(fullBleed: isConfirming)
            }
        }
    }

    private var playlistsSection: some View {
        managedSources(
            playlists, title: "M3U 播放列表", icon: .playlist, palette: .tangerine,
            edit: { editingPlaylist = $0 }
        ) { instance in
            Text(instance.name).foregroundStyle(.primary)
            Text(pluginSourceHost(instance.sourceURL))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let status = statuses[instance.id] {
                if let error = status.lastErrorMessage {
                    Text(SupportDiagnosticSanitizer.text(error))
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if let count = status.channelCount {
                    Text("\(count) 个频道")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private static let lastPlayedStyle = Date.RelativeFormatStyle(
        presentation: .named, locale: Locale(identifier: "zh_Hans")
    )

    private func directStreamsSection(_ bookmarks: [StreamBookmark]) -> some View {
        managedSources(
            bookmarks, title: "我的直链", icon: .bookmark, palette: .mintTeal,
            edit: { editingBookmark = $0 }
        ) { bookmark in
            let address = directStreamDisplayURL(bookmark.url)
            Text(verbatim: bookmark.title == bookmark.url ? address : bookmark.title)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: address)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Group {
                if let lastPlayed = bookmark.lastPlayedAt {
                    Text("上次播放 \(lastPlayed.formatted(Self.lastPlayedStyle))")
                } else {
                    Text("尚未播放")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func managedSources<Source: Identifiable, Details: View>(
        _ items: [Source], title: LocalizedStringResource, icon: KubaiIconName,
        palette: AngelLiveSettingIconPalette, edit: @escaping (Source) -> Void,
        @ViewBuilder details: @escaping (Source) -> Details
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PluginManagementSectionHeading(title: title, subtitleCount: items.count)
            groupedCard {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        Button {
                            edit(item)
                        } label: {
                            HStack(spacing: PluginManagementLayout.iconTextSpacing) {
                                PluginManagementToolIcon(icon: icon, palette: palette)
                                VStack(alignment: .leading, spacing: 4) {
                                    details(item)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, PluginManagementLayout.contentInset)
                            .padding(.vertical, PluginManagementLayout.itemSpacing)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                        }
                        .buttonStyle(PluginSourceGroupedRowButtonStyle())
                        .background(PluginManagementLayout.cardBackground)
                        if item.id != items.last?.id {
                            rowSeparator(fullBleed: false)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func groupedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .clipShape(.rect(cornerRadius: PluginSourceCardMetrics.cardCornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func rowSeparator(fullBleed: Bool) -> some View {
        HStack(spacing: 0) {
            Spacer()
                .frame(width: fullBleed ? 0 : PluginSourceCardMetrics.rowSeparatorLeading)
            Rectangle()
                .fill(Color(uiColor: .separator).opacity(0.65))
                .frame(height: 1 / max(displayScale, 1))
        }
        .background(PluginManagementLayout.cardBackground)
    }

    private func requestInlineConfirmation(for url: String, waitsForSwipeReset: Bool) {
        expandConfirmationTask?.cancel()
        pendingExpandSourceURL = nil
        guard confirmingSourceURL != url else { return }
        manager.errorMessage = nil
        warningFeedbackTrigger += 1

        guard waitsForSwipeReset, swipedSourceURLs.contains(url) else {
            withAnimation(expandAnimation) {
                confirmingSourceURL = url
            }
            return
        }

        pendingExpandSourceURL = url
        let fallbackDelay: Duration = reduceMotion ? .milliseconds(160) : .milliseconds(320)
        expandConfirmationTask = Task { @MainActor in
            do {
                try await Task.sleep(for: fallbackDelay)
            } catch {
                return
            }
            guard !Task.isCancelled, pendingExpandSourceURL == url, manager.sourceURLs.contains(url) else { return }
            pendingExpandSourceURL = nil
            withAnimation(expandAnimation) {
                confirmingSourceURL = url
            }
        }
    }

    private func cancelInlineConfirmation(for url: String) {
        expandConfirmationTask?.cancel()
        if pendingExpandSourceURL == url { pendingExpandSourceURL = nil }
        manager.errorMessage = nil
        withAnimation(cancelAnimation) {
            if confirmingSourceURL == url {
                confirmingSourceURL = nil
            }
        }
    }

    private func confirmDeleteSource(_ url: String, includesPlugins: Bool) {
        expandConfirmationTask?.cancel()
        removalOperation.remove(
            url,
            includesPlugins: includesPlugins,
            manager: manager,
            availability: availability,
            onError: {
                errorFeedbackTrigger += 1
            },
            finished: {
                successFeedbackTrigger += 1
            }
        )
    }
}
