import SwiftUI
import AngelLiveCore
import SharedAssets

extension View {
    func sourceAddSheet(
        isPresented: Binding<Bool>,
        onPlayDirectStream: @escaping (LiveModel) -> Void,
        onAdded: @escaping ([String]) -> Void
    ) -> some View {
        modifier(SourceAddSheet(isPresented: isPresented, onPlayDirectStream: onPlayDirectStream, onAdded: onAdded))
    }
}

/// The presenting stack can navigate only after the add sheet is off screen.
private struct SourceAddSheet: ViewModifier {
    private enum Destination {
        case plugins([String])
        case play(LiveModel)
    }

    @Binding var isPresented: Bool
    let onPlayDirectStream: (LiveModel) -> Void
    let onAdded: ([String]) -> Void
    @State private var pending: Destination?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: finish) {
            NavigationStack {
                PluginSourceAddView(
                    onPlayDirectStream: { pending = .play($0) },
                    onAdded: { pending = .plugins($0) }
                )
            }
        }
    }

    private func finish() {
        defer { pending = nil }
        switch pending {
        case .plugins(let urls): onAdded(urls)
        case .play(let room): onPlayDirectStream(room)
        case nil: break
        }
    }
}

struct DirectStreamPlayerDestination: ViewModifier {
    let player: LiveRoomNavigationState
    @Namespace private var namespace

    func body(content: Content) -> some View {
        content
            .roomPlayerPushDestination(player) { route in
                DetailPlayerView(route).roomEntryTransition(route.animation).fullUITabBarHidden()
            }
            .roomPlayerZoomCover(player, namespace: namespace) { route in
                DetailPlayerView(route).roomEntryTransition(route.animation)
            }
    }
}

struct PluginSourceAddView: View {
    @Environment(PluginSourceManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var input = ""
    @State private var selectedMode: UnifiedSourceInputMode = .auto
    @State private var processing = false
    @State private var completed = false
    @FocusState private var inputFocused: Bool
    @State private var localError: String?
    @State private var draft: UnifiedSourceInputResolution?
    @State private var shakeTrigger = 0
    @State private var detent: PresentationDetent = .medium
    @State private var addTask: Task<Void, Never>?
    var onPlayDirectStream: ((LiveModel) -> Void)?
    let onAdded: ([String]) -> Void

    var body: some View {
        Group {
            switch draft {
            case .playlist(let url, let preview):
                PlaylistEditorView(mode: .add(sourceURL: url), initialPreview: preview)
            case .directStream(let url, let suggestedTitle):
                DirectStreamConfirmView(url: url, suggestedTitle: suggestedTitle, onPlayDirectStream: onPlayDirectStream)
            default:
                inputForm
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .tint(PluginManagementLayout.primaryAction)
        .sensoryFeedback(.warning, trigger: shakeTrigger)
        .sensoryFeedback(.success, trigger: completed) { old, new in !old && new }
    }

    private var inputForm: some View {
        let shouldReduceMotion = reduceMotion
        let inputIsEmpty = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return sourceForm {
            VStack(spacing: PluginManagementLayout.textSpacing) {
                AngelLiveKubaiBadgeIcon(.link, tone: .accent, surface: .overlay, size: PluginManagementLayout.iconSize)
                    .accessibilityHidden(true)
                Text("添加来源").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("直播流链接、M3U 播放列表或订阅源")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: PluginManagementLayout.itemSpacing) {
                Picker("来源类型", selection: $selectedMode) {
                    Text("自动").tag(UnifiedSourceInputMode.auto)
                    Text("直链").tag(UnifiedSourceInputMode.directStream)
                    Text("列表").tag(UnifiedSourceInputMode.playlist)
                    Text("订阅源").tag(UnifiedSourceInputMode.pluginSource)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: .infinity, minHeight: PluginManagementLayout.minimumTarget)
                .disabled(processing)
                .onChange(of: selectedMode) { localError = nil }

                TextField("输入链接地址或订阅口令", text: $input)
                    .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().submitLabel(.go).onSubmit(add)
                    .focused($inputFocused).disabled(processing)
                    .onChange(of: input) { localError = nil }
                    .privacySensitive()
                    .sourceCard()
                    .overlay(RoundedRectangle(cornerRadius: PluginManagementLayout.cardRadius, style: .continuous).stroke(localError == nil ? Color.clear : .red, lineWidth: 1.5))
                    .keyframeAnimator(initialValue: CGFloat.zero, trigger: shakeTrigger) { content, x in
                        content.offset(x: shouldReduceMotion ? 0 : x)
                    } keyframes: { _ in
                        LinearKeyframe(-4, duration: 0.08)
                        LinearKeyframe(4, duration: 0.08)
                        LinearKeyframe(-3, duration: 0.08)
                        LinearKeyframe(2, duration: 0.08)
                        LinearKeyframe(0, duration: 0.08)
                    }

                Text(inputFeedback)
                    .font(.footnote).foregroundStyle(localError == nil ? Color.secondary : .red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, PluginManagementLayout.contentInset)
            }

            sourceSubmitButton("添加", processing: processing, completed: completed, action: add)
                .opacity(inputIsEmpty && !processing ? 0.45 : 1)
                .disabled(inputIsEmpty || processing || completed || manager.isManagementBusy)
                .accessibilityLabel(completed ? "来源已添加" : processing ? "正在读取来源" : "添加来源")
                .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.42), value: processing)
                .animation(.easeOut(duration: 0.2), value: completed)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") {
                    addTask?.cancel()
                    dismiss()
                }
                .disabled(completed)
            }
        }
        .interactiveDismissDisabled(processing)
        .onDisappear { addTask?.cancel() }
    }

    private var inputFeedback: String {
        if let localError { return localError }
        if completed { return "已添加来源" }
        if processing { return "正在读取来源…" }
        switch selectedMode {
        case .auto: return "也可以手动选择来源类型。"
        case .directStream: return "下一步可确认名称并选择是否立即播放。"
        case .playlist: return "下一步可预览频道和分组。"
        case .pluginSource: return "添加后会读取来源里的插件，不会自动安装。"
        }
    }

    private func add() {
        guard !processing, !completed, !manager.isManagementBusy else { return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { fail("请输入链接地址或订阅口令。"); return }
        inputFocused = false
        processing = true
        localError = nil
        addTask = Task {
            defer {
                processing = false
                addTask = nil
            }
            guard !Task.isCancelled else { return }
            guard await manager.commitPendingUninstallAsync() else {
                if !Task.isCancelled { fail(manager.errorMessage ?? "未能完成之前的卸载，请重试。") }
                return
            }
            guard !Task.isCancelled, !manager.isManagementBusy else { return }
            let result = await UnifiedSourceInputClassifier(pluginSourceManager: manager).resolve(value, mode: selectedMode)
            guard !Task.isCancelled else { return }
            switch result {
            case .playlist, .directStream:
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.26, extraBounce: 0)) {
                    if case .playlist = result { detent = .large }
                    draft = result
                }
            case .pluginSources(let urls):
                completed = true
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                guard !Task.isCancelled else { return }
                onAdded(urls)
                dismiss()
            case .failure(let message):
                fail(message)
            }
        }
    }

    private func fail(_ message: String) {
        localError = SupportDiagnosticSanitizer.text(message)
        shakeTrigger += 1
    }
}

@MainActor
private func sourceForm<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    ScrollView {
        VStack(spacing: PluginManagementLayout.iconTextSpacing, content: content)
            .padding(.horizontal, PluginManagementLayout.pageInset)
            .padding(.vertical, PluginManagementLayout.itemSpacing)
            .frame(maxWidth: PluginManagementLayout.readingWidth)
            .frame(maxWidth: .infinity)
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollDismissesKeyboard(.interactively)
    .background(PluginManagementLayout.pageBackground.ignoresSafeArea())
    .presentationBackground(PluginManagementLayout.pageBackground)
    .navigationBarTitleDisplayMode(.inline)
}

private extension View {
    func sourceCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(PluginManagementLayout.contentInset)
            .background(
                PluginManagementLayout.cardBackground,
                in: RoundedRectangle(cornerRadius: PluginManagementLayout.cardRadius, style: .continuous)
            )
    }
}

@MainActor
private func sourceSubmitButton(
    _ title: LocalizedStringKey, processing: Bool, completed: Bool = false, action: @escaping () -> Void
) -> some View {
    Button(action: action) {
        Text(title).font(.headline).foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(PluginManagementLayout.primaryAction, in: Capsule())
            .opacity(processing || completed ? 0 : 1)
            .overlay {
                if completed {
                    Image(systemName: "checkmark").font(.title2.bold()).foregroundStyle(.green)
                } else if processing {
                    ProgressView().controlSize(.large).tint(PluginManagementLayout.primaryAction)
                }
            }
            .contentShape(Rectangle())
    }
    .buttonStyle(PluginPressButtonStyle())
}

/// Only the editable address field needs the original link, including its query.
func directStreamDisplayURL(_ address: String) -> String {
    let base = address.prefix { $0 != "?" && $0 != "#" }
    return SupportDiagnosticSanitizer.url(String(base))
}

struct DirectStreamEditorView: View {
    let bookmark: StreamBookmark

    var body: some View {
        DirectStreamConfirmView(url: bookmark.url, suggestedTitle: bookmark.title, editing: bookmark)
    }
}

/// Both entry points use the same bookmark form inside their presenter's NavigationStack.
private struct DirectStreamConfirmView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var url: String
    @FocusState private var urlFocused: Bool
    @State private var actionTask: Task<Void, Never>?
    @State private var completed = false
    @State private var errorMessage: String?
    private let editing: StreamBookmark?
    private let onPlayDirectStream: ((LiveModel) -> Void)?

    init(
        url: String, suggestedTitle: String, editing: StreamBookmark? = nil,
        onPlayDirectStream: ((LiveModel) -> Void)? = nil
    ) {
        _title = State(initialValue: suggestedTitle)
        _url = State(initialValue: url)
        self.editing = editing
        self.onPlayDirectStream = onPlayDirectStream
    }

    private var finalTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedURL: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var busy: Bool { actionTask != nil }
    private var canSave: Bool {
        guard !busy, !completed, !finalTitle.isEmpty, !trimmedURL.isEmpty else { return false }
        guard let editing else { return true }
        return finalTitle != editing.title || trimmedURL != editing.url
    }

    var body: some View {
        sourceForm {
            fieldSection("名称") {
                TextField("名称", text: $title)
                    .privacySensitive()
                    .disabled(busy)
                    .submitLabel(editing == nil ? .done : .next)
                    .onSubmit { urlFocused = editing != nil }
                    .onChange(of: title) { errorMessage = nil }
            }
            fieldSection("链接") {
                if editing == nil {
                    Text(verbatim: directStreamDisplayURL(url))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    TextField("直播流链接", text: $url)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .disabled(busy)
                        .focused($urlFocused)
                        .onChange(of: url) { errorMessage = nil }
                }
            }
            if let errorMessage {
                FullUIPluginSourceErrorCard(title: "操作未完成", message: errorMessage)
                    .sourceCard()
            }
            if let editing {
                PluginInlineRemoval(
                    title: "删除直链", message: "删除后，使用这条直链的收藏和历史记录可能无法播放。",
                    confirmationTitle: "删除", disabled: busy, remove: { remove(editing) }
                )
            } else {
                VStack(spacing: PluginManagementLayout.itemSpacing) {
                    sourceSubmitButton("保存并播放", processing: busy && !completed) {
                        save(play: true)
                    }
                    .disabled(!canSave)
                    .opacity(completed || (!canSave && !busy) ? 0.45 : 1)
                    Button {
                        save(play: false)
                    } label: {
                        Group {
                            if completed {
                                Label("已添加到我的直链", systemImage: "checkmark").foregroundStyle(.green)
                            } else {
                                Text("仅添加到我的直链")
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: PluginManagementLayout.minimumTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canSave)
                }
            }
        }
        .navigationTitle(editing == nil ? "添加直链" : "编辑直链")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }.disabled(busy)
            }
            if editing != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save(play: false)
                    } label: {
                        if busy { ProgressView() } else { Text("保存") }
                    }
                    .accessibilityLabel(busy ? "正在保存更改" : "保存")
                    .disabled(!canSave)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { actionTask?.cancel() }
    }

    private func fieldSection<Content: View>(
        _ label: LocalizedStringResource, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: PluginManagementLayout.headerToCard) {
            PluginManagementEdgeText(text: label, style: .footnote)
                .foregroundStyle(PluginManagementLayout.secondaryText)
                .accessibilityAddTraits(.isHeader)
            content().sourceCard()
        }
    }

    private func save(play: Bool) {
        guard canSave else { return }
        let finalTitle = self.finalTitle
        let address = trimmedURL
        errorMessage = nil
        actionTask = Task {
            defer { actionTask = nil }
            guard !Task.isCancelled else { return }
            if let editing {
                let result = await UnifiedSourceInputClassifier().resolve(address, mode: .directStream)
                guard !Task.isCancelled else { return }
                guard case .directStream(let url, _) = result else {
                    errorMessage = "请输入有效的直播流链接。"
                    return
                }
                guard var updated = currentBookmark(for: editing) else { return }
                if StreamBookmarkService.shared.currentBookmarksSnapshot().contains(where: {
                    $0.id != editing.id && $0.url.trimmingCharacters(in: .whitespacesAndNewlines) == url
                }) {
                    errorMessage = "这条链接已在我的直链中。"
                    return
                }
                updated.title = finalTitle
                updated.url = url
                await StreamBookmarkService.shared.update(updated)
            } else {
                let bookmark = await StreamBookmarkService.shared.addOrUpdate(title: finalTitle, url: address)
                guard !Task.isCancelled else { return }
                if play {
                    onPlayDirectStream?(LiveModel.directStream(from: bookmark))
                } else {
                    completed = true
                    do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                }
            }
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    private func remove(_ original: StreamBookmark) {
        guard !busy else { return }
        actionTask = Task {
            defer { actionTask = nil }
            guard !Task.isCancelled, let current = currentBookmark(for: original) else { return }
            await StreamBookmarkService.shared.remove(current)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }

    // A playback timestamp may have changed while this sheet was open.
    private func currentBookmark(for original: StreamBookmark) -> StreamBookmark? {
        guard let current = StreamBookmarkService.shared.bookmark(id: original.id) else {
            errorMessage = "这条直链已被删除。"
            return nil
        }
        guard current.url == original.url, current.title == original.title else {
            errorMessage = "这条直链已更新，请重新打开后再试。"
            return nil
        }
        return current
    }
}
