import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

struct MacPlayerGuideInspector: View {
    let channel: PlaylistChannelID
    let close: () -> Void
    @State private var editor: PlaylistInstance?
    @State private var missing = false

    var body: some View {
        MacGuideInspector(model: .init(channel: channel), configure: {
            editor = PlaylistInstanceStore.shared.instance(id: channel.instanceID)
            missing = editor == nil
        }, close: close)
        .id(channel)
        .sheet(item: $editor) { instance in
            NavigationStack { MacPlaylistEditorView(mode: .edit(instance), focusGuide: true) }
                .macSettingsSheetPresentation()
                .frame(minWidth: 500, idealWidth: 560, minHeight: 440, idealHeight: 650)
        }
        .alert("播放列表已不可用", isPresented: $missing) { Button("好") {} }
    }
}

struct MacGuideInspector: View {
    @State var model: PlaylistTimelineModel
    let configure: () -> Void
    let close: () -> Void
    @State private var info = false
    @State private var expanded: Date?
    @State private var visible = true
    @State private var locate = 0
    @State private var refreshTask: Task<Void, Never>?
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                segment("节目单", value: false)
                segment("频道信息", value: true)
                Spacer(minLength: 0)
                ChannelBindingControl(model.picker, configure: model.phase == .unconfigured ? configure : nil)
                if model.phase != .unconfigured {
                    MacGuideIcon(symbol: "arrow.clockwise", label: "刷新节目源", busy: model.refreshing, action: refresh)
                        .disabled(model.refreshing)
                }
                MacGuideIcon(symbol: "xmark", label: "关闭节目单", action: close)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            if info {
                channelInformation
            } else {
                timeline
            }
        }
        .monospacedDigit()
        .frame(minWidth: 300, idealWidth: 328, maxWidth: 340, maxHeight: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .leading) {
            Color(nsColor: .separatorColor).frame(width: 1 / scale).accessibilityHidden(true)
        }
        .observePlaylistSchedule(model)
        .onDisappear { refreshTask?.cancel() }
        .accessibilityElement(children: .contain)
    }

    private func segment(_ title: String, value: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { info = value }
        } label: {
            Text(title).font(.system(size: 14, weight: info == value ? .semibold : .regular))
                .foregroundStyle(info == value ? Color.primary : .secondary)
                .lineLimit(1).fixedSize().frame(height: 44)
                .overlay(alignment: .bottom) {
                    if info == value {
                        Capsule(style: .continuous).fill(Color.guideRGB(0xD84622)).frame(width: 20, height: 3)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(info == value ? .isSelected : [])
    }

    @ViewBuilder private var timeline: some View {
        if model.showsDates { dates.padding(.horizontal, 16).padding(.bottom, 10) }
        if model.picker.warning != nil {
            ChannelBindingNotice(model.picker).padding(.horizontal, 16).padding(.bottom, 10)
        }
        switch model.phase {
        case .ready:
            PlaylistScheduleList(model: model, rowHeight: 44, locate: locate, visible: $visible) { item, live, rule in
                MacGuideRow(item: item, now: model.now, live: live, rule: rule, expanded: expanded == item.id) {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                        expanded = expanded == item.id ? nil : item.id
                    }
                }
                .padding(.vertical, live ? 6 : 0)
                .padding(.horizontal, 12)
            }
            .id(model.day)
        case .loading:
            ProgressView("正在载入节目单").controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty, .unconfigured:
            empty
        }
    }

    private var channelInformation: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.picker.name).font(.headline)
            LabeledContent("分组", value: model.picker.group)
            LabeledContent("tvg-id", value: model.picker.tvgID)
            LabeledContent("匹配方式", value: model.picker.status)
            Spacer()
        }
        .padding(16)
        .task { await model.picker.summary() }
    }

    private var dates: some View {
        HStack(spacing: 6) {
            ForEach(-1...1, id: \.self) { day in
                let selected = model.day == day
                let fill = Color.guideRGB(scheme == .dark ? 0xF2F2F7 : 0x1C1C1E)
                let ink = Color.guideRGB(scheme == .dark ? 0x1C1C1E : 0xFFFFFF)
                Button { choose(day) } label: {
                    Text(["昨天", "今天", "明天"][day + 1])
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? ink : Color.primary)
                        .frame(minWidth: 48, minHeight: 26)
                        .background(selected ? fill : Color.primary.opacity(0.07), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if model.hasCurrent && (model.day != 0 || !visible) {
                Button {
                    choose(0)
                    locate += 1
                } label: {
                    Text("定位现播").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.guideRGB(scheme == .dark ? 0xFF9276 : 0xC93400))
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(Color.guideRGB(0xD84622).opacity(0.12), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func choose(_ day: Int) {
        guard model.day != day else { return }
        expanded = nil
        visible = true
        model.day = day
    }

    private func refresh() {
        guard !model.refreshing else { return }
        refreshTask = Task { await model.refresh() }
    }

    private var empty: some View {
        let setup = model.phase == .unconfigured
        let muted = model.picker.unbound
        return AppEmptyStateView(icon: .calendarSearch, tone: .neutral, surface: .overlay,
                                 title: setup ? "暂未配置节目单" : (muted ? "已设为不关联节目单" : "未匹配到节目单"),
                                 message: setup || muted ? nil : "可手动选择对应频道，或刷新节目源。") {
            if setup {
                Button(action: configure) {
                    Text("配置节目单").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white).padding(.horizontal, 17).frame(height: 38)
                        .background(Color.guideRGB(scheme == .dark ? 0xD64521 : 0xD84622),
                                    in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                ChannelBindingEmptyActions(model.picker, refresh: refresh)
            }
        }
        .emptyIconSize(48)
    }
}

private struct MacGuideRow: View {
    let item: PlaylistProgramme
    let now: Date
    let live: Bool
    let rule: Bool
    let expanded: Bool
    let toggle: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if item.brief.isEmpty {
                content
            } else {
                Button(action: toggle) { content }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "简介已展开" : "简介已收起")
            }
        }
        .onHover { hovered = $0 }
    }

    private var content: some View {
        let past = item.start < now && !live
        let accent = Color.guideRGB(scheme == .dark ? 0xFF8869 : 0xC93400)
        return VStack(alignment: .leading, spacing: 7) {
            if live {
                HStack(spacing: 5) {
                    Circle().fill(accent).frame(width: 6, height: 6)
                    Text("正在播放").fontWeight(.semibold)
                    Text(item.timeRange)
                    Spacer(minLength: 2)
                    Text(item.remaining(at: now))
                }
                .font(.system(size: 11.5)).foregroundStyle(accent)
            }
            HStack(spacing: 7) {
                if !live {
                    Text(PlaylistProgramme.time(item.start))
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(width: 48, alignment: .leading)
                }
                Text(verbatim: item.title)
                    .font(.system(size: live ? 14 : 13, weight: live ? .semibold : .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(expanded ? nil : 1)
                if !item.brief.isEmpty {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
                }
            }
            if expanded {
                Text(verbatim: item.brief)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, live ? 0 : 55)
            }
            if let value = item.progress(at: now), live {
                Capsule().fill(Color.primary.opacity(0.1)).frame(height: 3)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule().fill(Color.guideRGB(0xE04E2A)).frame(width: geo.size.width * value)
                        }
                    }
            }
        }
        .foregroundStyle(past ? Color(nsColor: .tertiaryLabelColor) : .primary)
        .padding(.horizontal, 10).padding(.vertical, live || expanded ? 11 : 0)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(live ? Color.guideRGB(0xD84622).opacity(0.14) : Color.primary.opacity(hovered ? 0.04 : 0),
                    in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
        .overlay(alignment: .bottom) {
            if rule {
                Color(nsColor: .separatorColor).frame(height: 1 / scale).padding(.leading, 65)
            }
        }
    }
}

struct MacGuideIcon: View {
    let symbol: String
    let label: String
    var busy = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Group {
                if symbol == "arrow.clockwise" {
                    KubaiRefreshIcon(active: busy)
                } else {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                }
            }
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(hovered ? 0.08 : 0), in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(label).accessibilityLabel(Text(label))
    }
}
