import SwiftUI
import UIKit

struct PlayerBackSwipe: ViewModifier {
    let enabled: Bool
    let width: CGFloat
    let exitsFullscreen: Bool
    let revealsRoomList: Bool
    let onReturn: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.fullUIRoomPlayerReturnPreview) private var returnPreview
    @Environment(\.fullUIWindowContext) private var windowContext
    @Environment(\.roomPlayerSwipeAction) private var dismissRoom
    @State private var motion: Motion = .idle

    private enum Motion {
        case idle
        case awaitingRelease
        case dragging(origin: CGFloat, position: CGFloat)
        case settling(spring: PortraitPlayerSpring, returns: Bool)
        case dismissing(position: CGFloat)
    }

    private var direction: CGFloat { layoutDirection == .leftToRight ? 1 : -1 }

    private var isIdle: Bool {
        if case .idle = motion { return true }
        return false
    }

    private var sourcePreview: RoomPlayerReturnPreview? {
        guard !exitsFullscreen, !revealsRoomList, let returnPreview,
              (!isIdle || returnPreview.activeNavigationController != nil),
              returnPreview.size == windowContext?.window?.bounds.size else {
            return nil
        }
        return returnPreview
    }

    private var showsSource: Bool { revealsRoomList || sourcePreview != nil }

    private var spring: PortraitPlayerSpring? {
        guard case let .settling(spring, _) = motion else { return nil }
        return spring
    }

    private var isDismissing: Bool {
        if case .dismissing = motion { return true }
        return false
    }

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: spring == nil)) { timeline in
            let offset = position(at: timeline.date)
            let progress = width > 0 ? offset / width : 0
            let source = sourcePreview
            let showsSource = revealsRoomList || source != nil
            content
                .background(alignment: .leading) {
                    if showsSource && progress > 0 && progress < 1 {
                        Rectangle()
                            .fill(.black)
                            .shadow(color: .black.opacity(0.25 * (1 - 0.3 * progress)), radius: 10, x: -4 * direction)
                            .frame(width: 24)
                            .ignoresSafeArea(edges: .vertical)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .offset(x: direction * offset)
                .background {
                    ZStack {
                        if progress > 0, let source {
                            PlayerBackSourcePreview(snapshot: source.view)
                                .frame(width: source.size.width, height: source.size.height)
                                .offset(x: -direction * width * 0.3 * (1 - progress))
                        }
                        if progress > 0, showsSource || exitsFullscreen {
                            // Only a fullscreen exit needs an opaque backdrop. A disappearing
                            // preview must never turn the revealed list black.
                            Color.black.opacity(exitsFullscreen ? 1 : 0.1 * (1 - progress))
                        }
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .onChange(of: spring.map { reachedTarget($0, at: timeline.date) } == true) { _, finished in
                    if finished { finishSettlement() }
                }
        }
        .allowsHitTesting(!isDismissing)
        .environment(\.playerBackAction, enabled && !isDismissing ? PlayerPanAction(
            kind: .back, axis: .horizontal, sign: direction,
            begin: begin, update: update, end: end, cancel: cancel
        ) : nil)
        .environment(\.playerBackIsSettling, spring != nil)
        .environment(\.playerBackIsDismissing, isDismissing)
        .onChange(of: enabled) { _, enabled in
            if !enabled { resetMotion() }
        }
        .onChange(of: width) { _, width in
            if isDismissing {
                if width > 0 { motion = .dismissing(position: width) }
            } else {
                motion = .idle
            }
        }
        .onChange(of: layoutDirection) { resetMotion() }
        .onChange(of: exitsFullscreen) { resetMotion() }
        .onChange(of: reduceMotion) { resetMotion() }
    }

    private func resetMotion() {
        if !isDismissing { motion = .idle }
    }

    private func position(at date: Date) -> CGFloat {
        switch motion {
        case .idle, .awaitingRelease: 0
        case let .dragging(_, position): position
        case let .settling(spring, _): clamped(spring.position(at: date))
        case let .dismissing(position): position
        }
    }

    private func clamped(_ position: CGFloat) -> CGFloat {
        min(width, max(0, position))
    }

    private func begin(_ travel: CGFloat) {
        guard !isDismissing else { return }
        // A swipe that started without a usable preview must stay noninteractive
        // even if the stack or window becomes ready before the finger lifts.
        guard tracksPage else {
            motion = .awaitingRelease
            return
        }
        let current = position(at: .now)
        // Subtract the recognition slop when regrabbing so the page doesn't jump.
        let origin = spring == nil ? 0 : current - travel
        motion = .dragging(origin: origin, position: clamped(origin + travel))
    }

    private func update(_ travel: CGFloat) {
        guard case let .dragging(origin, _) = motion, tracksPage else { return }
        motion = .dragging(origin: origin, position: clamped(origin + travel))
    }

    private var tracksPage: Bool {
        !reduceMotion && (exitsFullscreen || (dismissRoom != nil && showsSource))
    }

    private func end(_ travel: CGFloat, _ velocity: CGFloat) {
        // Only this swipe counts when it interrupts a spring midway.
        let returns = travel > width * 0.5 || velocity > 800
        switch motion {
        case .awaitingRelease:
            finish(returns: returns, position: 0)
        case let .dragging(origin, _):
            settle(from: clamped(origin + travel), velocity: velocity, returns: returns)
        default:
            break
        }
    }

    private func cancel() {
        if case .awaitingRelease = motion {
            motion = .idle
            return
        }
        guard case let .dragging(_, position) = motion else { return }
        settle(from: position, velocity: 0, returns: false)
    }

    private func settle(from position: CGFloat, velocity: CGFloat, returns: Bool) {
        if !tracksPage {
            finish(returns: returns, position: 0)
            return
        }

        // Fullscreen returns to the same player. Restore its position before rotating.
        let target = returns && !exitsFullscreen ? width : 0
        if reduceMotion || position == target {
            finish(returns: returns, position: reduceMotion ? 0 : target)
        } else {
            motion = .settling(
                spring: PortraitPlayerSpring(from: position, to: target, velocity: velocity),
                returns: returns
            )
        }
    }

    private func finishSettlement() {
        guard case let .settling(spring, returns) = motion, reachedTarget(spring, at: .now) else { return }
        finish(returns: returns, position: spring.to)
    }

    private func reachedTarget(_ spring: PortraitPlayerSpring, at date: Date) -> Bool {
        // Commit as soon as the page moves offscreen, including a spring that briefly overshoots.
        spring.isFinished(at: date) || (spring.to > 0 && spring.position(at: date) >= spring.to)
    }

    private func finish(returns: Bool, position: CGFloat) {
        motion = returns && !exitsFullscreen ? .dismissing(position: position) : .idle
        #if DEBUG
        PlayerPagePan.trace(returns ? (exitsFullscreen ? "exit fullscreen" : "return") : "rebound")
        #endif
        guard returns else { return }
        if !exitsFullscreen, let dismissRoom {
            // The presenting binding owns the pop or dismissal, including after a completed preview.
            dismissRoom(afterPreview: position > 0)
        } else {
            onReturn()
        }
    }
}

private struct PlayerBackSourcePreview: UIViewRepresentable {
    let snapshot: UIView

    func makeUIView(context: Context) -> UIView { snapshot }
    func updateUIView(_ view: UIView, context: Context) {}
}

extension EnvironmentValues {
    @Entry var playerBackAction: PlayerPanAction?
    @Entry var playerBackIsSettling = false
    @Entry var playerBackIsDismissing = false
}
