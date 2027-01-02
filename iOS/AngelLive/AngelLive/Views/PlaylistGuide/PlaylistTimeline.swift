import SwiftUI
import SharedAssets
import AngelLiveDependencies

private nonisolated struct TimelineMeasurement: Equatable, Sendable {
    let current: Date?
    let viewport: CGSize
    let content: CGSize
}

struct PlaylistTimeline<Header: View>: View {
    let model: PlaylistTimelineModel
    var drawer = false
    let margin: CGFloat
    let configure: () -> Void
    @ViewBuilder let header: () -> Header
    @State private var expanded: Date?
    @State private var visible = true
    @State private var measured: TimelineMeasurement?
    @State private var positionedViewport: CGSize?
    @State private var returning = false
    @State private var refreshTask: Task<Void, Never>?
    @Namespace private var viewport
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var dark: Bool { scheme == .dark }
    private var layout: PlaylistGuideLayout {
        PlaylistGuideLayout(programmes: model.programmes, day: model.day, now: model.now)
    }
    private var anchor: UnitPoint { UnitPoint(x: 0.5, y: PlaylistGuideLayout.anchorY) }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    header()
                    if model.showsDates { dates(proxy) }
                    if model.picker.warning != nil {
                        ChannelBindingNotice(model.picker).padding(.top, 10)
                    }
                }
                .padding(.horizontal, margin)
                .fixedSize(horizontal: false, vertical: true)
                switch model.phase {
                case .loading:
                    PlaylistTimelineSkeleton().padding(.horizontal, margin)
                case .unconfigured, .empty:
                    placeholder
                case .ready:
                    GeometryReader { bounds in
                        rows(viewportSize: bounds.size, layout: layout)
                            .contentMargins(.top, drawer ? 0 : 8, for: .scrollContent)
                            .clipped()
                            .mask {
                                VStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                        .frame(height: drawer ? 12 : 8)
                                    Color.black
                                    if drawer {
                                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                            .frame(height: 20)
                                    }
                                }
                            }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: measured) {
                        guard let measured, let live = measured.current, live == layout.current,
                              measured.viewport.width > 0, measured.viewport.height > 0,
                              measured.content.width > 0, measured.content.height > 0,
                              positionedViewport != measured.viewport else { return }
                        // 只有当日内容与视口都完成布局后才定位。简介展开、时钟推进不抢走用户的滚动位置。
                        await Task.yield()
                        guard !Task.isCancelled, self.measured == measured, live == layout.current else { return }
                        withAnimation(reduceMotion || !returning ? nil : .snappy(duration: 0.24)) {
                            position(live, in: proxy, viewportHeight: measured.viewport.height)
                        }
                        positionedViewport = measured.viewport
                        returning = false
                    }
                    .onDisappear {
                        measured = nil
                        positionedViewport = nil
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .task(id: ObservationKey(day: model.day, active: phase == .active)) {
                if phase == .active { await model.observe() }
            }
            .onDisappear { refreshTask?.cancel() }
        }
    }

    private func position(_ live: Date, in proxy: ScrollViewProxy, viewportHeight: CGFloat) {
        if !drawer, let first = layout.firstVisibleRow(in: model.programmes, viewportHeight: viewportHeight) {
            proxy.scrollTo(first, anchor: .top)
        } else {
            proxy.scrollTo(live, anchor: anchor)
        }
    }

    private struct ObservationKey: Hashable {
        let day: Int
        let active: Bool
    }

    private func rows(viewportSize: CGSize, layout: PlaylistGuideLayout) -> some View {
        let coordinate = viewport
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(model.programmes) { item in
                    let current = item.id == layout.current
                    PlaylistGuideRow(programme: item, now: model.now, drawer: drawer,
                                     expanded: expanded == item.id, showsSeparator: layout.showsSeparator(after: item.id)) {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            expanded = expanded == item.id ? nil : item.id
                        }
                    }
                    .background {
                        if current {
                            Color.clear.onGeometryChange(for: Bool.self) { proxy in
                                let frame = proxy.frame(in: .named(coordinate))
                                return frame.minY < viewportSize.height && frame.maxY > 0
                            } action: { visible = $0 }
                        }
                    }
                    .padding(.vertical, current ? 6 : 0)
                    .id(item.id)
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, layout.topInset(viewportHeight: viewportSize.height, drawer: drawer))
            .padding(.bottom, layout.bottomInset(viewportHeight: viewportSize.height))
            .onGeometryChange(for: TimelineMeasurement.self) { geometry in
                TimelineMeasurement(current: layout.current, viewport: viewportSize, content: geometry.size)
            } action: { measured = $0 }
        }
        .coordinateSpace(name: viewport)
        .id(model.day)
    }

    private var placeholder: some View {
        let unconfigured = model.phase == .unconfigured
        let muted = model.picker.unbound
        let title = unconfigured ? "暂未配置节目单" : (muted ? "已设为不关联节目单" : "未匹配到节目单")
        let message = unconfigured ? "在播放列表设置中开启节目单后即可查看播出时间表"
            : (muted ? nil : "可以手动选择对应的节目单频道，或刷新节目源。")
        return AppEmptyStateView(icon: .calendarSearch, tone: .neutral, surface: .overlay,
                                 title: title, message: message) {
            if unconfigured {
                Button(action: configure) {
                    Text("配置节目单").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 20).frame(minHeight: 38).foregroundStyle(.white)
                        .background(Color.guideRGB(dark ? 0xD64521 : 0xD84622), in: Capsule(style: .continuous))
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                ChannelBindingEmptyActions(model.picker) {
                    guard !model.refreshing else { return }
                    refreshTask = Task { await model.refresh() }
                }
            }
        }
        .emptyIconSize(48)
        .verticalOpticalOffset(unconfigured ? -16 : nil)
    }

    private func dates(_ proxy: ScrollViewProxy) -> some View {
        let locate = model.hasCurrent && (model.day != 0 || (positionedViewport != nil && !visible))
        return HStack(spacing: 8) {
            ForEach(-1...1, id: \.self) { offset in
                let selected = model.day == offset
                let title = ["昨天", "今天", "明天"][offset + 1]
                Button {
                    guard !selected else { return }
                    changeDay(offset)
                } label: {
                    Text(title)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .padding(.horizontal, 12).frame(minWidth: 44, minHeight: drawer ? 30 : 32)
                        .background(dayFill(selected), in: Capsule(style: .continuous))
                        .foregroundStyle(dayInk(selected))
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier("playlist.guide.day.\(offset)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if locate {
                Button {
                    if let live = layout.current {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            position(live, in: proxy, viewportHeight: measured?.viewport.height ?? 0)
                        }
                    } else {
                        returning = true
                        changeDay(0)
                    }
                } label: {
                    Text("定位现播").font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.guideRGB(dark ? 0xFF8B6B : 0xD84622))
                        .padding(.horizontal, 10).frame(minHeight: 28)
                        .background(dark ? Color.guideRGB(0xE85632).opacity(0.18) : .guideRGB(0xFFF0EB),
                                    in: Capsule(style: .continuous))
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .accessibilityLabel("定位现播")
                .accessibilityIdentifier("playlist.guide.locate")
                .transition(.opacity)
            }
        }
        .accessibilityElement(children: .contain)
        .lineLimit(1).minimumScaleFactor(0.85)
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: locate)
    }

    private func changeDay(_ offset: Int) {
        model.day = offset
        expanded = nil
        visible = true
        measured = nil
        positionedViewport = nil
    }

    private func dayFill(_ selected: Bool) -> Color {
        if selected { return .guideRGB(dark || drawer ? 0xF2F2F7 : 0x1C1C1E) }
        if drawer { return .white.opacity(0.08) }
        return .guideRGB(dark ? 0x25262B : 0xF2F3F7)
    }

    private func dayInk(_ selected: Bool) -> Color {
        if selected { return dark || drawer ? .guideRGB(0x1C1C1E) : .white }
        if drawer { return .white.opacity(0.72) }
        return .guideRGB(dark ? 0xAEAEB2 : 0x636366)
    }
}
