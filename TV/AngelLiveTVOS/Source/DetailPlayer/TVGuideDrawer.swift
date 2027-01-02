import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

struct TVPlayerGuideOverlay: View {
    let channel: PlaylistChannelID
    let close: () -> Void
    @Environment(AppState.self) private var app
    @State private var editor: PlaylistInstance?
    @State private var missing = false

    var body: some View {
        TVGuideDrawer(model: .init(channel: channel), configure: {
            editor = PlaylistInstanceStore.shared.instance(id: channel.instanceID)
            missing = editor == nil
        }, close: close)
        .id(channel)
        .fullScreenCover(item: $editor) { instance in
            TVPlaylistEditView(instance: instance, focusGuide: true) { editor = nil }.environment(app)
        }
        .alert("播放列表已不可用", isPresented: $missing) { Button("好") {} }
    }
}

struct TVGuideDrawer: View {
    @State var model: PlaylistTimelineModel
    let configure: () -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Date?
    @State private var visible = true
    @State private var locate = 0
    @State private var refreshTask: Task<Void, Never>?
    @FocusState private var focus: Stop?

    private enum Stop: Hashable {
        case close, refresh, binding, warning, alternate, day(Int), locate, action, programme(Date)
    }

    private var initialFocus: Stop {
        switch model.phase {
        case .unconfigured, .empty: return .action
        case .loading: return .close
        case .ready:
            let layout = PlaylistGuideLayout(programmes: model.programmes, day: model.day, now: model.now)
            if let current = layout.current {
                return .programme(current)
            }
            return model.showsDates ? .day(model.day) : .binding
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                TVSurface.drawerScrim.ignoresSafeArea().accessibilityHidden(true)
                ZStack(alignment: .topLeading) {
                    if model.picker.presented {
                        TelevisionChannelBindingPicker(model.picker, controlStyle: TVSettingButtonStyle())
                            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            header
                            if model.showsDates || model.picker.warning != nil {
                                VStack(spacing: 10) {
                                    if model.showsDates { dates }
                                    if let warning = model.picker.warning { notice(warning) }
                                }
                            }
                            switch model.phase {
                            case .ready: schedule
                            case .loading:
                                ProgressView("正在载入节目单")
                                    .font(TVTypography.cardTitle)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            case .empty, .unconfigured: empty
                            }
                        }
                    }
                }
                .monospacedDigit()
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.guideRGB(0x161922))
                .clipShape(.rect(cornerRadius: 28, style: .continuous))
                .tvPlayerPanelFrame(in: geometry.size)
                .transition(.tvRightDrawerTransition(reduceMotion: reduceMotion))
            }
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .focusSection()
        .defaultFocus($focus, initialFocus)
        .onChange(of: model.phase) { _, phase in
            if phase == .empty || phase == .unconfigured { focus = .action }
            if phase == .ready && !model.hasCurrent { focus = initialFocus }
        }
        .onChange(of: model.picker.presented) { _, presented in
            if !presented { focus = .binding }
        }
        .tvBackCommand {
            if model.picker.presented { model.picker.presented = false } else { close() }
        }
        .observePlaylistSchedule(model)
        .onDisappear { refreshTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("节目单").font(TVTypography.sectionTitle).accessibilityAddTraits(.isHeader)
            Spacer()
            if model.phase != .unconfigured {
                icon(.refresh, "arrow.clockwise", "刷新节目源", action: refresh)
            }
            let setup = model.phase == .unconfigured
            icon(.binding, "link", setup ? "配置节目单" : "频道绑定设置",
                 action: setup ? configure : model.picker.open)
            icon(.close, "xmark", "关闭节目单", action: close)
        }
        .focusSection()
    }

    private func icon(_ stop: Stop, _ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        let selected = focus == stop
        return Button(action: action) {
            Group {
                if stop == .refresh && model.refreshing {
                    ProgressView().tint(selected ? TVSurface.focusForeground : .white)
                } else {
                    Image(systemName: symbol).font(TVTypography.panelSection)
                }
            }
            .frame(width: 56, height: 56)
            .modifier(TVGuideFocus(active: selected))
        }
        .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled().focused($focus, equals: stop)
        .accessibilityLabel(Text(label))
    }

    private var dates: some View {
        HStack(spacing: 12) {
            ForEach(-1...1, id: \.self) { day in
                let selected = model.day == day
                Button { choose(day) } label: {
                    Text(["昨天", "今天", "明天"][day + 1])
                        .font(TVTypography.panelSection)
                        .frame(width: 110, height: 56)
                        .modifier(TVGuideFocus(active: focus == .day(day), tinted: selected))
                }
                .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
                .focused($focus, equals: .day(day))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if model.hasCurrent && (model.day != 0 || !visible) {
                Button {
                    choose(0)
                    locate += 1
                } label: {
                    Text("定位现播").font(TVTypography.panelSection)
                        .padding(.horizontal, 22).frame(height: 56)
                        .modifier(TVGuideFocus(active: focus == .locate, tinted: true))
                }
                .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
                .focused($focus, equals: .locate)
            }
        }
        .focusSection()
    }

    private var schedule: some View {
        PlaylistScheduleList(model: model, rowHeight: 88, spacing: 12, locate: locate, visible: $visible,
                             positionFocus: { focus = .programme($0) }) { item, live, _ in
            Button {
                guard !item.brief.isEmpty else { return }
                withAnimation(TVMotion.panelSubpage(reduceMotion: reduceMotion)) {
                    expanded = expanded == item.id ? nil : item.id
                }
            } label: {
                TVGuideProgrammeRow(item: item, now: model.now, live: live, expanded: expanded == item.id,
                                    focused: focus == .programme(item.id))
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled()
            .focused($focus, equals: .programme(item.id))
            .padding(.horizontal, 12)
            .accessibilityHint(item.brief.isEmpty ? "" : expanded == item.id ? "收起简介" : "展开简介")
            .accessibilityIdentifier(live ? "playlist.guide.live" : "playlist.guide.programme")
            .onMoveCommand { direction in
                if direction == .up && model.programmes.first?.id == item.id {
                    focus = model.showsDates ? .day(model.day) : .binding
                }
            }
        }
        .id(model.day)
        .focusSection()
        .scrollIndicators(.hidden)
        .padding(.horizontal, -12)
    }

    private func choose(_ day: Int) {
        guard model.day != day else { return }
        expanded = nil
        visible = true
        model.day = day
        focus = .day(day)
    }

    private func refresh() {
        guard !model.refreshing else { return }
        refreshTask = Task { await model.refresh() }
    }

    private func notice(_ text: String) -> some View {
        let active = focus == .warning
        return HStack(spacing: 8) {
            Circle().fill(Color.guideRGB(0xFBBF24)).frame(width: 6, height: 6)
            Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.guideRGB(0xFCD34D))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: model.picker.open) {
                Text("重新绑定").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? Color.guideRGB(0x111318) : .guideRGB(0xFDE68A))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(active ? Color.white : Color.guideRGB(0xFBBF24).opacity(0.24),
                                in: .rect(cornerRadius: 6, style: .continuous))
                    .frame(height: 44).contentShape(.rect)
            }
            .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled().focused($focus, equals: .warning)
            .fixedSize().padding(.vertical, -8)
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .frame(minHeight: 40, maxHeight: 48).fixedSize(horizontal: false, vertical: true)
        .background(Color.guideRGB(0xF59E0B).opacity(0.15), in: .rect(cornerRadius: 12, style: .continuous))
    }

    private var empty: some View {
        let setup = model.phase == .unconfigured
        let muted = model.picker.unbound
        return VStack(spacing: 22) {
            SettingRowKubaiIcon(.calendarSearch, tone: .neutral, size: 48, frameWidth: 48)
                .accessibilityHidden(true)
            Text(setup ? "暂未配置节目单" : (muted ? "已设为不关联节目单" : "未匹配到节目单"))
                .font(TVTypography.sectionTitle)
            if !muted {
                Text(setup ? "在播放列表中启用节目单并选择节目源。" : "可手动选择对应频道，或刷新节目源。")
                    .font(.system(size: 23)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                emptyAction(setup ? "配置节目单" : muted ? "更改绑定设置" : "手动绑定频道",
                            stop: .action, run: setup ? configure : model.picker.open)
                if !setup && !muted { emptyAction("刷新节目源", stop: .alternate, run: refresh) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyAction(_ title: String, stop: Stop, run: @escaping () -> Void) -> some View {
        let background = stop == .alternate ? Color.guideRGB(0x2C2C2E)
            : model.picker.unbound ? .guideRGB(0xE85632).opacity(0.18) : .guideRGB(0xD64521)
        return Button(action: run) {
            Text(title).font(.system(size: 23, weight: .semibold))
                .padding(.horizontal, 24).frame(height: model.phase == .unconfigured ? 56 : 38)
                .foregroundStyle(focus == stop ? Color.guideRGB(0x111318) : .white)
                .background(focus == stop ? .white : background, in: Capsule(style: .continuous))
                .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(TVSettingButtonStyle()).focusEffectDisabled().focused($focus, equals: stop)
    }
}

private struct TVGuideFocus: ViewModifier {
    let active: Bool
    var tinted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .foregroundStyle(active ? TVSurface.focusForeground : Color.white)
            .background(active ? Color.white : (tinted ? Color.guideRGB(0xE04E2A).opacity(0.26) : TVSurface.cardFill),
                        in: Capsule(style: .continuous))
            .scaleEffect(active && !reduceMotion ? 1.03 : 1)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: active)
    }
}

private struct TVGuideProgrammeRow: View {
    let item: PlaylistProgramme
    let now: Date
    let live: Bool
    let expanded: Bool
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let coral = Color.guideRGB(0xE04E2A)
        let accent = focused ? Color.guideRGB(0xC93400) : coral
        let ink = focused ? TVSurface.focusForeground : Color.white
        let past = !live && item.start < now
        VStack(alignment: .leading, spacing: 12) {
            if live {
                HStack(spacing: 8) {
                    Circle().fill(accent).frame(width: 10, height: 10)
                    Text("正在播放").fontWeight(.semibold).foregroundStyle(accent)
                    Text(item.timeRange)
                    Spacer(minLength: 2)
                    Text(item.remaining(at: now))
                }
                .font(.system(size: 24, weight: .medium))
            }
            HStack(spacing: 18) {
                if !live {
                    Text(PlaylistProgramme.time(item.start))
                        .font(.system(size: 24, weight: .medium))
                        .frame(width: 84, alignment: .leading)
                }
                Text(verbatim: item.title).font(TVTypography.panelSection)
                    .lineLimit(expanded ? nil : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !item.brief.isEmpty {
                    Image(systemName: "chevron.down").font(TVTypography.cardMeta)
                        .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
                }
            }
            if expanded {
                Text(verbatim: item.brief)
                    .font(.system(size: 23)).tvGuideLineHeight()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if live, let value = item.progress(at: now) {
                GeometryReader { geo in
                    Capsule().fill(ink.opacity(0.18))
                        .overlay(alignment: .leading) {
                            Capsule().fill(accent).frame(width: geo.size.width * value)
                        }
                }
                .frame(height: 4)
            }
        }
        .foregroundStyle(ink.opacity(past && !focused ? 0.66 : 1))
        .padding(.vertical, 18).padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: 88)
        .background(focused ? Color.white : (live ? coral.opacity(0.22) : TVSurface.cardFill),
                    in: .rect(cornerRadius: 18, style: .continuous))
        .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
    }
}

private extension View {
    @ViewBuilder func tvGuideLineHeight() -> some View {
        if #available(tvOS 26.0, *) { lineHeight(.multiple(factor: 1.45)) }
        else { lineSpacing(10) }
    }
}
