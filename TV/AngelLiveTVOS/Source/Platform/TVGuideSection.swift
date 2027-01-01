import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct TVGuideSection: View {
    @Bindable var draft: PlaylistGuideDraft
    var service: RemoteInputService?
    var toggleFocus: FocusState<TVPluginFocus?>.Binding?
    var consumedInput: (UUID) -> Void = { _ in }
    @FocusState private var localFocus: TVPluginFocus?
    @State private var editing = false
    @State private var frequencies = false
    @State private var refreshTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("节目单").font(TVTypography.sectionTitle).accessibilityAddTraits(.isHeader)
            Button {
                draft.enabled.toggle()
                frequencies = false
            } label: {
                TVSettingRowSurface(title: Label("启用节目单", systemImage: "calendar.badge.clock"),
                                    minimumHeight: 76, flatFill: TVSurface.cardFill) { focused in
                    TVGraphicalToggleTrack(isOn: draft.enabled, isFocused: focused)
                }
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            .focused(toggleFocus ?? $localFocus, equals: .playlistGuide)
            .accessibilityValue(draft.enabled ? "已启用" : "已停用")
            .disabled(!draft.loaded || draft.unavailable)
            if draft.enabled {
                ForEach(draft.automaticRows) { row($0) }
                ForEach(draft.customRows) { row($0) }
                TVGuideAction("添加自定义节目源 URL", symbol: "plus") { edit(nil) }
                frequency
                Button { refresh(nil) } label: {
                    TVSettingRowSurface(title: Text(draft.coverageTitle), subtitle: Text(draft.coverageDetail),
                                        minimumHeight: 96, flatFill: TVSurface.cardFill) { focused in
                        Text(draft.refreshing.isEmpty ? "立即更新" : "更新中…")
                            .font(TVTypography.cardMeta)
                            .foregroundStyle(focused ? Color.guideRGB(0xC93400) : .guideRGB(0xFF9575))
                            .padding(.horizontal, 18).frame(height: 52)
                            .background(Color.guideRGB(0xE04E2A).opacity(0.15), in: Capsule(style: .continuous))
                    }
                }
                .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            }
            if let error = draft.error, !editing {
                Text(error).font(TVTypography.cardMeta).foregroundStyle(Color.guideRGB(0xFF958B))
            }
            Text(PlaylistGuideDraft.syncNote).font(.system(size: 23))
                .foregroundStyle(.white.opacity(0.78)).lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit().focusSection()
        .animation(TVMotion.panelSubpage(reduceMotion: reduceMotion), value: draft.enabled)
        .tvModalPresentation(isPresented: $editing, onDismiss: { draft.cancelEditor() }) {
            TVGuideURLDrawer(draft: draft, service: service, consumedInput: consumedInput) { editing = false }
        }
        .onDisappear { refreshTask?.cancel() }
    }

    private var frequency: some View {
        VStack(spacing: 10) {
            Button { frequencies.toggle() } label: {
                TVSettingRowSurface(title: Text("自动更新频率"), minimumHeight: 76, flatFill: TVSurface.cardFill) { _ in
                    HStack(spacing: 12) {
                        Text(draft.frequency.guideTitle).font(TVTypography.cardMeta)
                        Image(systemName: frequencies ? "chevron.up" : "chevron.down").font(TVTypography.cardMeta)
                    }
                }
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            if frequencies {
                ForEach(GuideFrequency.allCases, id: \.self) { item in
                    TVGuideAction(item.guideTitle, symbol: draft.frequency == item ? "checkmark" : "clock") {
                        draft.frequency = item
                        frequencies = false
                    }
                    .accessibilityAddTraits(draft.frequency == item ? .isSelected : [])
                }
            }
        }
        .animation(TVMotion.panelSubpage(reduceMotion: reduceMotion), value: frequencies)
    }

    private func row(_ item: PlaylistGuideDraft.Source) -> some View {
        let selected = draft.selected(item)
        let status = draft.status(item)
        let busy = status.kind == .loading
        let name = item.candidate.displayName
        return HStack(spacing: 10) {
            Button { draft.toggle(item) } label: {
                TVSettingRowSurface(title: TVGuideSourceLabel(name: name, automatic: item.manual == nil, status: status),
                                    minimumHeight: 100, flatFill: TVSurface.cardFill) { _ in
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(TVTypography.cardTitle)
                }
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            .accessibilityValue(selected ? "已启用" : "已停用")
            TVGuideSourceAction(symbol: "arrow.clockwise", label: "刷新" + name, busy: busy) { refresh(item) }
                .disabled(!selected || busy || !draft.refreshing.isEmpty)
            if item.manual != nil {
                TVGuideSourceAction(symbol: "pencil", label: "编辑" + name) { edit(item) }
                if draft.manual.count > 1 {
                    move(item, offset: -1)
                    move(item, offset: 1)
                }
                TVGuideSourceAction(symbol: "trash", label: "移除" + name) { draft.delete(item.id) }
            }
        }
        .focusSection()
    }

    private func move(_ item: PlaylistGuideDraft.Source, offset: Int) -> some View {
        let target = draft.neighbor(of: item, offset: offset)
        return TVGuideSourceAction(symbol: offset == 1 ? "arrow.down" : "arrow.up",
                                   label: (offset == 1 ? "下移" : "上移") + item.candidate.displayName) {
            if let target { draft.move(item.id, to: target) }
        }.disabled(target == nil)
    }

    private func edit(_ item: PlaylistGuideDraft.Source?) {
        draft.begin(item)
        editing = true
    }

    private func refresh(_ item: PlaylistGuideDraft.Source?) {
        guard draft.refreshing.isEmpty else { return }
        refreshTask = Task { await draft.refresh(item) }
    }
}

private struct TVGuideSourceLabel: View {
    let name: String
    let automatic: Bool
    let status: PlaylistGuideDraft.Health
    @Environment(\.isFocused) private var focused

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if automatic {
                    Text("自动发现")
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(Color.guideRGB(focused ? 0x185591 : 0xA1CFFF))
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(Color.blue.opacity(0.16), in: Capsule(style: .continuous))
                        .fixedSize()
                }
            }
            HStack(spacing: 10) {
                if status.kind == .ready || status.kind == .failed {
                    Circle().fill(status.kind == .ready ? Color.green : Color.red).frame(width: 12, height: 12)
                }
                if status.kind == .loading { ProgressView().controlSize(.small) }
                Text(status.text).font(.system(size: 23)).lineLimit(1)
                    .foregroundStyle((focused ? TVSurface.focusForeground : .white).opacity(0.8))
            }
        }
        .padding(.vertical, 12)
    }
}

private struct TVGuideSourceAction: View {
    let symbol: String
    let label: String
    var busy = false
    let action: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(TVTypography.cardTitle)
                .frame(width: 56, height: 56)
                .rotationEffect(.degrees(busy && !reduceMotion ? 360 : 0))
                .animation(busy && !reduceMotion ? .linear(duration: 1).repeatForever(autoreverses: false) : nil,
                           value: busy)
                .foregroundStyle(focused ? TVSurface.focusForeground : .white)
                .background(focused ? .white : TVSurface.cardFill, in: .rect(cornerRadius: 18, style: .continuous))
                .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
        }
        .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
        .focused($focused).accessibilityLabel(Text(label))
    }
}

struct TVGuideAction: View {
    let title: String
    let symbol: String
    let primary: Bool
    let action: () -> Void

    init(_ title: String, symbol: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.primary = primary
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            TVSettingRowSurface(title: Text(title), minimumHeight: 76,
                                flatFill: primary ? .guideRGB(0xD84622) : TVSurface.cardFill) { _ in
                Image(systemName: symbol).font(TVTypography.cardTitle)
            }
        }
        .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
    }
}
