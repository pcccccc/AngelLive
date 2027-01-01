import SwiftUI
import SharedAssets
import AngelLiveDependencies

struct PlaylistTimeline: View {
    @State var model: PlaylistTimelineModel
    var drawer = false
    let configure: () -> Void
    @State private var expanded: Date?
    @State private var visible = true
    @State private var located = false
    @State private var returning = false
    @State private var refreshTask: Task<Void, Never>?
    @Namespace private var viewport
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass

    private var margin: CGFloat { drawer || widthClass == .regular ? 20 : 16 }
    private var dark: Bool { scheme == .dark }
    private var live: Date? {
        guard model.day == 0 else { return nil }
        return model.programmes.first { $0.progress(at: model.now) != nil }?.id
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                dates(proxy).padding(.horizontal, margin)
                switch model.phase {
                case .loading:
                    PlaylistTimelineSkeleton().padding(.horizontal, margin)
                case .unconfigured, .empty:
                    placeholder
                case .ready:
                    GeometryReader { bounds in
                        let scroll = rows(height: bounds.size.height)
                        if drawer && !model.programmes.isEmpty {
                            scroll.mask {
                                VStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                        .frame(height: 12)
                                    Color.black
                                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                        .frame(height: 20)
                                }
                            }
                        } else { scroll }
                    }
                    .task(id: live) {
                        guard let live, !located || returning else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion || !returning ? nil : .snappy(duration: 0.24)) {
                            proxy.scrollTo(live, anchor: .center)
                        }
                        located = true
                        returning = false
                    }
                }
            }
            .task(id: ObservationKey(day: model.day, active: phase == .active)) {
                if phase == .active { await model.observe() }
            }
            .onDisappear { refreshTask?.cancel() }
        }
    }

    private struct ObservationKey: Hashable {
        let day: Int
        let active: Bool
    }

    private func rows(height: CGFloat) -> some View {
        let coordinate = viewport
        let nowPlayingID = live
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(model.programmes) { item in
                    let current = item.id == nowPlayingID
                    PlaylistGuideRow(programme: item, now: model.now, drawer: drawer,
                                     expanded: expanded == item.id, last: model.programmes.last?.id == item.id) {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            expanded = expanded == item.id ? nil : item.id
                        }
                    }
                    .id(item.id)
                    .background {
                        if current {
                            Color.clear.onGeometryChange(for: Bool.self) { proxy in
                                let frame = proxy.frame(in: .named(coordinate))
                                return frame.minY < height && frame.maxY > 0
                            } action: { visible = $0 }
                            .onDisappear { visible = false }
                        }
                    }
                }
            }
            .padding(.horizontal, margin)
            .padding(.top, drawer ? 12 : 2)
            .padding(.bottom, 20)
        }
        .coordinateSpace(name: viewport)
        .id(model.day)
    }

    private var placeholder: some View {
        let unconfigured = model.phase == .unconfigured
        let title = unconfigured ? "暂未配置节目单" : "暂无匹配的节目信息"
        let fill = unconfigured ? Color.guideRGB(dark ? 0xD64521 : 0xD84622)
                                : .guideRGB(dark ? 0x2C2C2E : 0xF2F3F7)
        return AppEmptyStateView(icon: .calendarSearch, tone: .neutral, surface: .overlay,
                                 title: title, message: unconfigured ? "在播放列表设置中开启节目单后即可查看播出时间表" : nil) {
            Button {
                if unconfigured { configure() }
                else { refreshTask = Task { await model.refresh() } }
            } label: {
                HStack(spacing: 6) {
                    if model.refreshing { ProgressView().controlSize(.mini) }
                    Text(unconfigured ? "配置节目单" : "刷新节目源")
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(minHeight: 34)
                .foregroundStyle(unconfigured ? Color.white : .primary)
                .background(fill, in: Capsule(style: .continuous))
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(model.refreshing)
        }
    }

    private func dates(_ proxy: ScrollViewProxy) -> some View {
        let locate = model.hasCurrent && (model.day != 0 || !visible)
        return HStack(spacing: 8) {
            ForEach(-1...1, id: \.self) { offset in
                let selected = model.day == offset
                Button {
                    guard !selected else { return }
                    changeDay(offset)
                } label: {
                    Text(["昨天", "今天", "明天"][offset + 1])
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .padding(.horizontal, 12).frame(minWidth: 44, minHeight: drawer ? 30 : 32)
                        .background(dayFill(selected), in: Capsule(style: .continuous))
                        .foregroundStyle(dayInk(selected))
                        .frame(minHeight: 44).contentShape(.rect)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if locate {
                Button {
                    if let live {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                            proxy.scrollTo(live, anchor: .center)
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
                .transition(.opacity)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: locate)
    }

    private func changeDay(_ offset: Int) {
        model.day = offset
        expanded = nil
        visible = true
        located = false
    }

    private func dayFill(_ selected: Bool) -> Color {
        if drawer { return .white.opacity(selected ? 0.22 : 0.08) }
        if selected { return .guideRGB(dark ? 0xF2F2F7 : 0x1C1C1E) }
        return .guideRGB(dark ? 0x25262B : 0xF2F3F7)
    }

    private func dayInk(_ selected: Bool) -> Color {
        if drawer { return .white.opacity(selected ? 1 : 0.72) }
        if selected { return dark ? .guideRGB(0x1C1C1E) : .white }
        return .guideRGB(dark ? 0xAEAEB2 : 0x636366)
    }
}
