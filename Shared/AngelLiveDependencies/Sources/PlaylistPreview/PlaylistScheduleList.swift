import SwiftUI

public extension PlaylistProgramme {
    func remaining(at now: Date) -> String {
        guard let end, progress(at: now) != nil else { return "" }
        let seconds = end.timeIntervalSince(now)
        return seconds < 60 ? "即将结束" : "剩余 \(Int(ceil(seconds / 60))) 分钟"
    }
}

public extension View {
    func observePlaylistSchedule(_ model: PlaylistTimelineModel) -> some View {
        modifier(ObservePlaylistSchedule(model: model))
    }
}

private struct ObservePlaylistSchedule: ViewModifier {
    let model: PlaylistTimelineModel
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.task(id: phase == .active ? model.day : nil) {
            if phase == .active { await model.observe() }
        }
    }
}

// 布局测量回调只传递时间和尺寸，不捕获泛型行视图的元类型。
private struct ScheduleMeasurement: Equatable, Sendable {
    let live: Date?
    let viewport: CGSize
    let content: CGSize
}

/// 桌面和电视沿用相同的单日锚点。聚焦和展开由宿主处理，内容高度变化不重复夺取位置。
public struct PlaylistScheduleList<Row: View>: View {
    private let model: PlaylistTimelineModel
    private let rowHeight: CGFloat
    private let spacing: CGFloat
    private let locate: Int
    @Binding private var visible: Bool
    private let positionFocus: (Date) -> Void
    private let row: (PlaylistProgramme, Bool, Bool) -> Row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var viewport
    @State private var measurement: ScheduleMeasurement?
    @State private var positioned: Int?

    public init(model: PlaylistTimelineModel, rowHeight: CGFloat, spacing: CGFloat = 0,
                locate: Int, visible: Binding<Bool>, positionFocus: @escaping (Date) -> Void = { _ in },
                @ViewBuilder row: @escaping (PlaylistProgramme, Bool, Bool) -> Row) {
        self.model = model
        self.rowHeight = rowHeight
        self.spacing = spacing
        self.locate = locate
        _visible = visible
        self.positionFocus = positionFocus
        self.row = row
    }

    public var body: some View {
        let layout = PlaylistGuideLayout(programmes: model.programmes, day: model.day, now: model.now)
        let space = viewport
        let live = layout.current
        ScrollViewReader { reader in
            GeometryReader { bounds in
                let size = bounds.size
                ScrollView {
                    VStack(spacing: spacing) {
                        ForEach(model.programmes) { programme in
                            let current = programme.id == live
                            row(programme, current, layout.showsSeparator(after: programme.id))
                                .background {
                                    if current {
                                        Color.clear.onGeometryChange(for: Bool.self) { proxy in
                                            let rect = proxy.frame(in: .named(space))
                                            return rect.minY < size.height && rect.maxY > 0
                                        } action: { visible = $0 }
                                    }
                                }
                                .id(programme.id)
                        }
                    }
                    .padding(.top, layout.topInset(viewportHeight: size.height, drawer: spacing > 0,
                                                    rowHeight: rowHeight + spacing))
                    .padding(.bottom, layout.bottomInset(viewportHeight: size.height, rowHeight: rowHeight + spacing))
                    .onGeometryChange(for: ScheduleMeasurement.self) { proxy in
                        ScheduleMeasurement(live: live, viewport: size, content: proxy.size)
                    } action: { measurement = $0 }
                }
                .coordinateSpace(name: viewport)
                .task(id: measurement) {
                    guard let measurement, let id = measurement.live, id == live,
                          measurement.viewport.height > 0, measurement.viewport.width > 0,
                          measurement.content.height > 0, measurement.content.width > 0,
                          positioned == nil else { return }
                    await place(id, using: reader, animated: false)
                }
                .task(id: locate) {
                    guard let live, let positioned, positioned != locate else { return }
                    await place(live, using: reader, animated: !reduceMotion)
                }
            }
        }
    }

    private func place(_ id: Date, using reader: ScrollViewProxy, animated: Bool) async {
        await Task.yield()
        guard !Task.isCancelled, measurement?.live == id else { return }
        positionFocus(id)
        await Task.yield()
        guard !Task.isCancelled, measurement?.live == id else { return }
        withAnimation(animated ? .snappy(duration: 0.24) : nil) {
            reader.scrollTo(id, anchor: UnitPoint(x: 0.5, y: PlaylistGuideLayout.anchorY))
        }
        positioned = locate
    }
}
