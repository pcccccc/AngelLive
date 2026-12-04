import SwiftUI
import UIKit

@MainActor @Observable
final class PlayerDrawerInteraction {
    fileprivate(set) var blocksButtonActivation = false
    @ObservationIgnored var excludedWindowRect: CGRect = .zero
}

struct RoomSwitcherDrawerSwipe: ViewModifier {
    let width: CGFloat
    let trailingClearance: CGFloat
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var offset: CGFloat = 0
    @State private var dragOrigin: CGFloat?
    @State private var settlement: Settlement?
    @State private var interaction = PlayerDrawerInteraction()

    private var direction: CGFloat { layoutDirection == .leftToRight ? 1 : -1 }
    private var travel: CGFloat { width + trailingClearance }

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: settlement == nil)) { timeline in
            draggable(content)
                .offset(x: direction * clamped(settlement?.offset(at: timeline.date) ?? offset))
                .onChange(of: settlement?.hasFinished(at: timeline.date) == true) { _, finished in
                    if finished { finishSettlement(at: timeline.date) }
                }
        }
    }

    private func draggable(_ content: Content) -> some View {
        content
            .environment(interaction)
            .allowsHitTesting(!interaction.blocksButtonActivation)
            .background {
                DrawerPan(
                    interaction: interaction,
                    onBegan: { beginDrag(translation: $0 * direction) },
                    onChanged: { updateDrag(translation: $0 * direction) },
                    onEnded: { endDrag(translation: $0 * direction, velocity: $1 * direction) },
                    onCancelled: cancelDrag
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    private func beginDrag(translation: CGFloat) {
        if let settlement {
            // Catch the drawer at its current on-screen position during a return or dismissal.
            dragOrigin = clamped(settlement.offset(at: .now)) - translation
            self.settlement = nil
        } else {
            dragOrigin = offset
        }
        updateDrag(translation: translation)
    }

    private func updateDrag(translation: CGFloat) {
        guard let dragOrigin else { return }
        offset = clamped(dragOrigin + translation)
    }

    private func endDrag(translation: CGFloat, velocity: CGFloat) {
        guard dragOrigin != nil else { return }
        updateDrag(translation: translation)
        // Keep a slow half-width drag reversible. A flick gets up to 130 pt of projected travel.
        let projectedOffset = offset + min(130, max(-130, velocity * 0.15))
        settle(to: projectedOffset > width * 0.55 ? travel : 0, velocity: velocity)
    }

    private func cancelDrag() {
        guard dragOrigin != nil else { return }
        settle(to: 0, velocity: 0)
    }

    private func settle(to target: CGFloat, velocity: CGFloat) {
        dragOrigin = nil
        if reduceMotion || offset == target {
            if target > 0 {
                // With Reduce Motion, fade out from the point where the user released the drawer.
                onDismiss()
            } else {
                offset = target
            }
        } else {
            settlement = Settlement(from: offset, target: target, velocity: velocity)
        }
    }

    private func finishSettlement(at date: Date) {
        guard let settlement, settlement.hasFinished(at: date) else { return }
        offset = settlement.target
        self.settlement = nil
        if offset > 0 { onDismiss() }
    }

    private func clamped(_ position: CGFloat) -> CGFloat {
        min(travel, max(0, position))
    }

    private struct Settlement {
        private static let spring = Spring(duration: 0.28, bounce: 0)
        private let start = Date.now
        let from: CGFloat
        let target: CGFloat
        let velocity: CGFloat
        private let duration: TimeInterval

        init(from: CGFloat, target: CGFloat, velocity: CGFloat) {
            self.from = from
            self.target = target
            self.velocity = velocity
            duration = Self.spring.settlingDuration(
                target: target - from, initialVelocity: velocity, epsilon: 0.5
            )
        }

        func hasFinished(at date: Date) -> Bool {
            date.timeIntervalSince(start) >= duration
        }

        func offset(at date: Date) -> CGFloat {
            guard !hasFinished(at: date) else { return target }
            return from + Self.spring.value(
                target: target - from,
                initialVelocity: velocity,
                time: max(0, date.timeIntervalSince(start))
            )
        }
    }
}

// Use the same cancellable UIKit pan on every supported OS. A simultaneous
// SwiftUI drag also lets a row button finish tracking on iOS 17.
private struct DrawerPan: UIViewRepresentable {
    let interaction: PlayerDrawerInteraction
    let onBegan: (CGFloat) -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    let onCancelled: () -> Void

    func makeUIView(context: Context) -> Anchor {
        Anchor(configuration: self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Anchor, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.configuration = self
        view.attach()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.detach()
    }

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        var configuration: DrawerPan
        // The player's presentation guard allows this recognizer on its host.
        private let pan = PlayerPagePanGestureRecognizer()

        init(configuration: DrawerPan) {
            self.configuration = configuration
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = true
            pan.delegate = self
            pan.addTarget(self, action: #selector(handlePan))
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        func attach() {
            guard window != nil else { return }
            var responder = next
            while let current = responder {
                if var controller = current as? UIViewController {
                    while let parent = controller.parent { controller = parent }
                    if let host = controller.viewIfLoaded, isDescendant(of: host) {
                        if pan.view !== host { host.addGestureRecognizer(pan) }
                        return
                    }
                }
                responder = current.next
            }
        }

        func detach() {
            pan.view?.removeGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window, touch.view?.window === window else { return false }
            let location = touch.location(in: window)
            guard convert(bounds, to: window).contains(location) else { return false }
            let excluded = configuration.interaction.excludedWindowRect
            if !excluded.isEmpty, excluded.insetBy(dx: -4, dy: -4).contains(location) { return false }
            var hitView = touch.view
            while let view = hitView {
                if view is UIControl { return false }
                if view === pan.view { break }
                hitView = view.superview
            }
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let travel = pan.travel
            return abs(travel.x) > abs(travel.y) * 1.25
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            other is UITapGestureRecognizer || (other.view as? UIScrollView)?.panGestureRecognizer === other
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            // A button can begin tracking pressure before there is enough motion
            // to choose an axis. The scroll pan and discrete taps still wait.
            !(other is UITapGestureRecognizer) && !(other is UIPanGestureRecognizer)
        }

        @objc private func handlePan() {
            let translation = pan.travel.x
            switch pan.state {
            case .began:
                configuration.interaction.blocksButtonActivation = true
                configuration.onBegan(translation)
            case .changed: configuration.onChanged(translation)
            case .ended:
                configuration.onEnded(translation, pan.velocity(in: window).x)
                finishButtonTracking()
            case .cancelled:
                configuration.onCancelled()
                finishButtonTracking()
            default: break
            }
        }

        private func finishButtonTracking() {
            // SwiftUI can deliver a simultaneous button's release in this same
            // UIKit event. Re-enable activation after that event has finished.
            Task { @MainActor in
                guard pan.state != .began, pan.state != .changed else { return }
                configuration.interaction.blocksButtonActivation = false
            }
        }
    }
}
