import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct PlaylistGuideSection: View {
    @Bindable var draft: PlaylistGuideDraft
    #if DEBUG
    var previewOnly = false
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var refreshTask: Task<Void, Never>?
    @State private var dragPrefix = UUID().uuidString
    @FocusState private var inputFocused: Bool

    private var dark: Bool { scheme == .dark }
    private var tint: Color { .guideRGB(dark ? 0xFF7A59 : 0xD84622) }
    private var secondaryTint: Color { .guideRGB(dark ? 0xFF8B6B : 0xD4431F) }
    private var secondaryFill: Color { dark ? .guideRGB(0xE85632).opacity(0.18) : .guideRGB(0xFFF0EB) }

    var body: some View {
        Section {
            Toggle(isOn: $draft.enabled) {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.clock").font(.system(size: 20))
                        .foregroundStyle(Color.guideRGB(0x14B8A6)).accessibilityHidden(true)
                    Text("启用节目单")
                }
            }
            .disabled(!draft.loaded || draft.unavailable)
            .id("playlist.guide.toggle")
            .onChange(of: draft.enabled) { _, enabled in
                if !enabled {
                    refreshTask?.cancel()
                    draft.cancelEditor()
                }
            }

            if draft.enabled {
                ForEach(draft.automaticRows) { source in
                    row(source, movable: false)
                }
                ForEach(draft.customRows) { source in
                    row(source, movable: draft.manual.count > 1)
                        .swipeActions {
                            Button("删除", systemImage: "trash", role: .destructive) { draft.delete(source.id) }
                        }
                        .dropDestination(for: String.self) { values, _ in
                            guard let token = values.first, token.hasPrefix(dragPrefix) else { return false }
                            draft.move(String(token.dropFirst(dragPrefix.count)), to: source.id)
                            return true
                        }
                    if draft.editor == source.id { input }
                }
                if draft.editor == "" {
                    input
                } else {
                    Button { draft.begin() } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill").font(.system(size: 18))
                                .foregroundStyle(Color.guideRGB(0xD84622))
                            Text("添加自定义节目源 URL").font(.system(size: 15, weight: .medium))
                        }
                        .foregroundStyle(tint)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                Picker("自动更新频率", selection: $draft.frequency) {
                    Text("手动").tag(GuideFrequency.manual)
                    Text("每 6 小时").tag(GuideFrequency.sixHours)
                    Text("每 12 小时").tag(GuideFrequency.twelveHours)
                    Text("每日").tag(GuideFrequency.daily)
                }
                .pickerStyle(.menu)
                coverage
            }
            if let message = draft.error {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("节目单")
        } footer: {
            VStack(alignment: .leading, spacing: 0) {
                Text("节目源地址、启停开关与优先级排序将随 iCloud 自动同步；下载的节目单缓存仅保存在本机。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // 覆盖系统表单页脚继承的减淡层级，使用系统增强对比度的次级标签色。
            .foregroundStyle(Color.primary, Color(uiColor: UIColor { traits in
                .secondaryLabel.resolvedColor(with: traits.modifyingTraits { $0.accessibilityContrast = .high })
            }))
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: draft.enabled)
        .onDisappear { refreshTask?.cancel() }
    }

    private func row(_ source: PlaylistGuideDraft.Source, movable: Bool) -> some View {
        HStack(spacing: 0) {
            PlaylistGuideSourceRow(source: source, selected: draft.selected(source), health: draft.status(source),
                                   toggle: { draft.toggle(source) }, edit: { draft.begin(source) },
                                   refresh: { refresh(source) })
            if movable {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 44).contentShape(.rect)
                    .draggable(dragPrefix + source.id)
                    .accessibilityLabel("调整优先级")
                    .accessibilityAdjustableAction { direction in
                        guard let index = draft.manual.firstIndex(where: { $0.reference == source.id }) else { return }
                        let target = direction == .increment ? index - 1 : index + 1
                        if draft.manual.indices.contains(target) { draft.move(source.id, to: draft.manual[target].reference) }
                    }
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 5, bottom: 8, trailing: movable ? 12 : 8))
    }

    private var input: some View {
        HStack(spacing: 8) {
            TextField("https://guide.example.invalid/epg.xml.gz", text: $draft.address)
                .keyboardType(.URL).textContentType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .privacySensitive()
                .focused($inputFocused).submitLabel(.done)
                .onSubmit { draft.applyAddress() }
                .onAppear { inputFocused = true }
                .accessibilityLabel("节目源 URL")
            Button { draft.cancelEditor() } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    .frame(width: 32, height: 44).contentShape(.rect)
            }
            .accessibilityLabel("取消输入")
            Button { draft.applyAddress() } label: {
                Text(draft.editor == "" ? "添加" : "完成")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(secondaryTint)
                    .padding(.horizontal, 13).frame(height: 32)
                    .background(secondaryFill, in: Capsule(style: .continuous))
                    .frame(height: 44).contentShape(.rect)
            }
            .disabled(draft.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .buttonStyle(.plain)
    }

    private var coverage: some View {
        let stats = draft.displayedCoverage
        let updated = stats.updated.map { " · 上次更新 " + PlaylistProgramme.time($0) } ?? ""
        let total = draft.channelCount > 0 ? draft.channelCount : stats.total
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("有效覆盖 \(stats.matched) / \(total) 个频道")
                    .font(.system(size: 14, weight: .medium))
                Text("共 \(stats.programmes.formatted()) 条有效节目\(updated)")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .monospacedDigit()
            Spacer(minLength: 0)
            Button { refresh(nil) } label: {
                Text(draft.refreshing.isEmpty ? "立即更新" : "更新中…")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(secondaryTint).padding(.horizontal, 13)
                    .frame(height: 34).background(secondaryFill, in: Capsule(style: .continuous))
                    .frame(height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).fixedSize()
            .disabled(!draft.refreshing.isEmpty)
        }
    }

    private func refresh(_ source: PlaylistGuideDraft.Source?) {
        guard draft.refreshing.isEmpty else { return }
        refreshTask = Task {
            #if DEBUG
            if previewOnly {
                let rows = source.map { [$0] } ?? (draft.automaticRows + draft.customRows)
                draft.refreshing = Set(rows.filter { draft.selected($0) }.map(\.id))
                defer { draft.refreshing.removeAll() }
                try? await Task.sleep(for: .seconds(2))
                return
            }
            #endif
            await draft.refresh(source)
        }
    }
}

private struct PlaylistGuideSourceRow: View {
    let source: PlaylistGuideDraft.Source
    let selected: Bool
    let health: PlaylistGuideDraft.Health
    let toggle: () -> Void
    let edit: () -> Void
    let refresh: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var dark: Bool { scheme == .dark }
    private var failed: Bool { health.kind == .failed }
    private var busy: Bool { health.kind == .loading }
    private var danger: Color { .guideRGB(dark ? 0xFF6961 : 0xD92D20) }
    private var refreshFill: Color {
        if failed { return dark ? danger.opacity(0.15) : .guideRGB(0xFEF2F2) }
        return .guideRGB(dark ? 0x2C2C2E : 0xF2F3F7)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? Color.guideRGB(0xD84622) : Color(uiColor: .tertiaryLabel))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel((selected ? "停用" : "启用") + source.candidate.displayName)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if source.manual == nil { details }
            else {
                Button(action: edit) { details.contentShape(.rect) }
                    .accessibilityHint("编辑节目源地址")
            }
            Button(action: refresh) {
                arrow
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(failed ? danger : .secondary)
                    .frame(width: 28, height: 28).background(refreshFill, in: Circle())
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .disabled(!selected || busy)
            .accessibilityLabel("刷新" + source.candidate.displayName)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var arrow: some View {
        let image = Image(systemName: "arrow.clockwise")
        if #available(iOS 18, *) {
            image.symbolEffect(.rotate, isActive: busy && !reduceMotion)
        } else if busy && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1 / 30)) { tick in
                let turn = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                image.frame(width: 18, height: 18).rotationEffect(.degrees(360 * turn))
            }
        } else { image }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(verbatim: source.candidate.displayName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                if source.manual == nil {
                    Text("自动发现")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.guideRGB(dark ? 0x68A4FA : 0x1D6FE8))
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(dark ? Color.guideRGB(0x388BFD).opacity(0.18) : .guideRGB(0xEBF3FF),
                                    in: Capsule(style: .continuous))
                        .fixedSize()
                }
            }
            HStack(spacing: 5) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else if failed || health.kind == .ready {
                    Circle().fill(Color.guideRGB(failed ? 0xFF3B30 : 0x34C759))
                        .frame(width: 5.5, height: 5.5)
                }
                Text(verbatim: health.text)
                    .font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(failed ? danger : .secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

extension View {
    func playlistEditorColumn(canSave: Bool, save: @escaping () -> Void) -> some View {
        self
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .safeAreaInset(edge: .bottom) { PlaylistSaveButton(enabled: canSave, action: save) }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
    }

    @ViewBuilder func playlistEditorPresentation() -> some View {
        if #available(iOS 18, *), AppConstants.Device.isIPad {
            presentationSizing(.form)
        } else {
            self
        }
    }
}

private struct PlaylistSaveButton: View {
    let enabled: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text("保存播放列表").font(.headline).foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.guideRGB(scheme == .dark ? 0xD64521 : 0xD84622),
                            in: .rect(cornerRadius: 14, style: .continuous))
                .opacity(enabled ? 1 : 0.46)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
