import AngelLiveCore
import SwiftUI

public struct PlaylistCellViewport: Equatable, Sendable {
    let fraction: Double
    public init(frame: CGRect = .zero, viewport: CGRect = .zero, scrolling: Bool = false) {
        let overlap = frame.intersection(viewport)
        fraction = scrolling || frame.isEmpty || overlap.isEmpty ? 0 :
            min(1, overlap.width * overlap.height / (frame.width * frame.height))
    }
}

extension EnvironmentValues {
    @Entry var playlistViewport: PlaylistCellViewport?
    @Entry var playlistPhoto: PlaylistPhoto?
    @Entry var televisionDemand: PlaylistPreviewDemand?
}

public extension View {
    func playlistCellViewport(_ viewport: PlaylistCellViewport) -> some View {
        environment(\.playlistViewport, viewport)
    }
}

struct PlaylistPreviewDemand: Equatable, Sendable {
    let identity: PreviewIdentity
    let interval: DateInterval?
    let selected: Bool

    /// 每次可见期新建租约。即使 SwiftUI 先创建新任务，旧任务的释放也只作用于旧租约。
    func hold(fraction: Double, focused: Bool, hovering: Bool) async {
        guard !Task.isCancelled, fraction > 0 else { return }
        #if os(tvOS)
        guard focused else { return }
        #elseif os(iOS)
        guard fraction >= 0.6 else { return }
        #else
        guard fraction >= 0.6 || hovering || focused else { return }
        #endif
        let lease = PreviewDemandLease(identity: identity, visibleFraction: fraction, focused: focused,
                                       hovering: hovering, programme: interval)
        let scheduler = PreviewScheduler.shared
        await scheduler.update(lease)
        let lifetime = AsyncStream<Void>.makeStream()
        for await _ in lifetime.stream {}
        lifetime.continuation.finish()
        await scheduler.release(lease.id)
    }
}

#if os(tvOS)
struct TelevisionPreviewLease: ViewModifier {
    @Environment(\.isFocused) private var focused
    @Environment(\.televisionDemand) private var demand

    func body(content: Content) -> some View {
        content.task(id: focused ? demand : nil) {
            if let demand, focused { await demand.hold(fraction: 1, focused: true, hovering: false) }
        }
    }
}
#else
struct VisiblePreviewLease: ViewModifier {
    let demand: PlaylistPreviewDemand?
    @Environment(\.playlistViewport) private var cell
    @Environment(\.isFocused) private var focused
    #if os(macOS)
    @Environment(\.appearsActive) private var active
    @State private var hovering = false
    @State private var visibleWindow = false
    #else
    private let active = true
    private let hovering = false
    private let visibleWindow = true
    #endif
    @State private var geometry = Geometry()

    private struct Geometry: Equatable {
        var frame = CGRect.zero
        var viewport = CGRect.zero
    }

    private struct Request: Equatable {
        let demand: PlaylistPreviewDemand
        let fraction: Double
        let position: CGPoint
        let focused: Bool
        let hovering: Bool
    }

    private var request: Request? {
        guard active, visibleWindow, let demand else { return nil }
        let observed = cell ?? PlaylistCellViewport(frame: geometry.frame, viewport: geometry.viewport)
        guard observed.fraction > 0 else { return nil }
        return Request(demand: demand, fraction: observed.fraction,
                       position: cell == nil ? geometry.frame.origin : .zero,
                       focused: prioritised(demand), hovering: hovering)
    }

    private func prioritised(_ demand: PlaylistPreviewDemand) -> Bool {
        #if os(macOS)
        focused || demand.selected
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        let request = request
        let measure = demand != nil && cell == nil
        content
            .onGeometryChange(for: Geometry.self) { proxy in
                guard measure else { return Geometry() }
                guard let bounds = proxy.bounds(of: .scrollView) else {
                    let frame = proxy.frame(in: .global)
                    return Geometry(frame: frame, viewport: frame)
                }
                return Geometry(frame: proxy.frame(in: .scrollView),
                                viewport: CGRect(origin: .zero, size: bounds.size))
            } action: { value in
                if demand != nil && cell == nil { geometry = value }
            }
            #if os(macOS)
            .onHover { hovering = $0 }
            .background { if demand != nil { PreviewWindowObserver(visible: $visibleWindow) } }
            #endif
            .task(id: request) {
                guard let request else { return }
                await request.demand.hold(fraction: request.fraction, focused: request.focused, hovering: request.hovering)
            }
    }
}

#if os(macOS)
private struct PreviewWindowObserver: NSViewRepresentable {
    @Binding var visible: Bool

    final class Probe: NSView {
        var report: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                             NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                             NSWindow.didChangeOcclusionStateNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: window)
                }
            }
            refresh()
        }

        @objc private func refresh() {
            let shown = window.map { $0.isKeyWindow && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
            Task { @MainActor [weak self] in self?.report?(shown) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = { visible = $0 }
        return probe
    }

    func updateNSView(_ nsView: Probe, context: Context) {}
}
#endif
#endif
