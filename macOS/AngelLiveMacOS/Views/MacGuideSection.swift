import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct MacGuideSection: View {
    @Bindable var draft: PlaylistGuideDraft
    @State private var refreshTask: Task<Void, Never>?
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var accent: Color { .guideRGB(scheme == .dark ? 0xFF9477 : 0xC93400) }

    var body: some View {
        Section {
            Toggle(isOn: $draft.enabled) {
                HStack(spacing: 9) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 18)).foregroundStyle(Color.guideRGB(0x14B8A6))
                        .accessibilityHidden(true)
                    Text("启用节目单")
                }
            }
            .toggleStyle(.switch).id("playlist.guide.toggle")
            .disabled(!draft.loaded || draft.unavailable)
            .onChange(of: draft.enabled) { _, enabled in
                if !enabled { draft.cancelEditor() }
            }
            if draft.enabled {
                ForEach(draft.automaticRows) { item in source(item) }
                ForEach(draft.customRows) { item in
                    source(item)
                    if draft.editor == item.id { input }
                }
                if draft.editor == "" {
                    input
                } else {
                    Button { draft.begin() } label: {
                        Label("添加自定义节目源 URL", systemImage: "plus.circle.fill")
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain).disabled(draft.editor != nil)
                }
                Picker("自动更新频率", selection: $draft.frequency) {
                    ForEach(GuideFrequency.allCases, id: \.self) { Text($0.guideTitle).tag($0) }
                }
                .pickerStyle(.menu)
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(draft.coverageTitle).font(.system(size: 13, weight: .medium))
                        Text(draft.coverageDetail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button { refresh(nil) } label: {
                        Text(draft.refreshing.isEmpty ? "立即更新" : "更新中…")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(accent)
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(Color.guideRGB(0xD84622).opacity(0.12), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain).fixedSize().disabled(!draft.refreshing.isEmpty)
                }
            }
            if let error = draft.error { Text(error).foregroundStyle(.red) }
        } header: {
            Text("节目单")
        } footer: {
            Text(PlaylistGuideDraft.syncNote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: draft.enabled)
        .onDisappear { refreshTask?.cancel() }
    }

    private func source(_ item: PlaylistGuideDraft.Source) -> some View {
        let active = draft.selected(item)
        let status = draft.status(item)
        let busy = status.kind == .loading
        let name = item.candidate.displayName
        return HStack(spacing: 8) {
            Button { draft.toggle(item) } label: {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(active ? accent : Color.secondary)
                    .frame(width: 24, height: 24).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text((active ? "停用" : "启用") + name))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    let address = Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                    if item.manual == nil {
                        address
                        Text("自动发现").font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color.guideRGB(scheme == .dark ? 0x9AC7FF : 0x175DB9))
                            .padding(.horizontal, 6).frame(height: 18)
                            .background(Color.blue.opacity(0.12), in: Capsule(style: .continuous)).fixedSize()
                    } else {
                        Button { draft.begin(item) } label: { address.contentShape(.rect) }
                            .buttonStyle(.plain).help("编辑节目源").disabled(draft.editor != nil)
                    }
                }
                HStack(spacing: 5) {
                    if busy { ProgressView().controlSize(.mini) }
                    if status.kind == .ready || status.kind == .failed {
                        Circle().fill(status.kind == .failed ? Color.red : .green).frame(width: 6, height: 6)
                    }
                    Text(status.text).font(.system(size: 11.5)).lineLimit(1)
                        .foregroundStyle(status.kind == .failed ? Color.red : .secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                MacGuideIcon(symbol: "arrow.clockwise", label: "刷新" + name, busy: busy) { refresh(item) }
                    .disabled(!active || busy || !draft.refreshing.isEmpty)
                if item.manual != nil {
                    if draft.manual.count > 1 {
                        move(item, offset: -1)
                        move(item, offset: 1)
                    }
                    MacGuideIcon(symbol: "trash", label: "删除" + name) { draft.delete(item.id) }
                }
            }
        }
    }

    private func move(_ item: PlaylistGuideDraft.Source, offset: Int) -> some View {
        let target = draft.neighbor(of: item, offset: offset)
        return MacGuideIcon(symbol: offset < 0 ? "arrow.up" : "arrow.down",
                            label: (offset < 0 ? "上移" : "下移") + item.candidate.displayName) {
            if let target { draft.move(item.id, to: target) }
        }.disabled(target == nil)
    }

    private var input: some View {
        HStack {
            TextField("节目源 URL", text: $draft.address).textFieldStyle(.plain)
                .focused($inputFocused).onSubmit { draft.applyAddress() }
            Button("取消") { draft.cancelEditor() }.buttonStyle(.plain)
            Button { draft.applyAddress() } label: {
                Text(draft.editor == "" ? "添加" : "完成").foregroundStyle(accent)
                    .padding(.horizontal, 12).frame(height: 26)
                    .background(Color.guideRGB(0xD84622).opacity(0.12), in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(draft.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { inputFocused = true }
    }

    private func refresh(_ item: PlaylistGuideDraft.Source?) {
        guard draft.refreshing.isEmpty else { return }
        refreshTask = Task { await draft.refresh(item) }
    }
}

struct MacPlaylistSaveButton: View {
    let enabled: Bool
    let save: () -> Void

    var body: some View {
        Button(action: save) {
            Text("保存播放列表").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : .secondary).padding(.horizontal, 16)
                .frame(height: 32)
                .background(enabled ? Color.guideRGB(0xD84622) : Color.primary.opacity(0.08),
                            in: .rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(!enabled)
    }
}
