import AngelLiveCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct PlayerPanAction {
    enum Kind: String {
        case back, page, hideControls, restoreControls, episode, seek, openDrawer
    }

    let kind: Kind
    let axis: Axis
    var sign: CGFloat = 1
    let begin: (CGFloat) -> Void
    let update: (CGFloat) -> Void
    var canEnd: (CGPoint) -> Bool = { _ in true }
    let end: (CGFloat, CGFloat) -> Void
    let cancel: () -> Void

    func component(of point: CGPoint) -> CGFloat {
        (axis == .horizontal ? point.x : point.y) * sign
    }
}

/// The presentation dismissal guard permits the player page's own pan.
final class PlayerPagePanGestureRecognizer: UIPanGestureRecognizer {
    private(set) var start: CGPoint?
    private var end: CGPoint?
    var routing: PlayerPanRouting?

    var travel: CGPoint {
        guard let start, let window = view?.window else { return .zero }
        let point = end ?? location(in: window)
        return CGPoint(x: point.x - start.x, y: point.y - start.y)
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        if state == .began || state == .changed,
           let host = view, let otherView = preventingGestureRecognizer.view,
           otherView.isDescendant(of: host) {
            return false
        }
        return super.canBePrevented(by: preventingGestureRecognizer)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if start == nil, let touch = touches.first, let window = view?.window {
            start = touch.location(in: window)
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        // UIKit asks shouldBegin only once. Wait out diagonal motion before it can fail the whole drag.
        if routing?.waitsForIntent == true, state == .possible,
           let start, let window = view?.window, let touch = touches.first {
            let point = touch.location(in: window)
            let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
            guard let intent = routing?.lock(delta) else { return }
            if intent == .ignored {
                state = .failed
                return
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, let window = view?.window {
            end = touch.location(in: window)
        }
        super.touchesEnded(touches, with: event)
    }

    override func reset() {
        super.reset()
        start = nil
        end = nil
        routing = nil
    }
}

extension View {
    func excludingPlayerPan(_ scope: PlayerPanRouting.Exclusion, when enabled: Bool = true) -> some View {
        anchorPreference(key: PlayerPagePan.ExcludedBounds.self, value: .bounds) {
            enabled ? [(scope, $0)] : []
        }
    }
}

struct PlayerPagePan: ViewModifier {
    typealias Direction = PlayerPanRouting.Direction
    typealias Route = (Direction, CGPoint, UIWindow, PlayerPanAction?) -> PlayerPanAction?

    struct ExcludedBounds: PreferenceKey {
        typealias Value = [(PlayerPanRouting.Exclusion, Anchor<CGRect>)]
        static var defaultValue: Value { [] }
        static func reduce(value: inout Value, nextValue: () -> Value) {
            value.append(contentsOf: nextValue())
        }
    }

    var route: Route?
    var mode: PlayerPanRouting.Mode = .standard
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.playerBackAction) private var backAction
    @Environment(\.playerBackIsSettling) private var backIsSettling
    @Environment(\.playerBackIsDismissing) private var backIsDismissing

    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(ExcludedBounds.self) { excluded in
            GeometryReader { geometry in
                PlayerPagePanAnchor(
                    enabled: route != nil || backAction != nil || backIsDismissing,
                    routesAdditionalSwipes: route != nil,
                    layoutDirection: layoutDirection,
                    mode: mode,
                    excludedBounds: excluded.map { ($0.0, geometry[$0.1]) },
                    route: { direction, start, window in
                        if backIsDismissing { return nil }
                        if backIsSettling && direction != .back { return nil }
                        if let route {
                            return route(direction, start, window, backAction)
                        }
                        return direction == .back ? backAction : nil
                    }
                )
            }
            .ignoresSafeArea(.container)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    #if DEBUG
    private static let tracing = ProcessInfo.processInfo.arguments.contains("-AngelLivePlayerSwipeTrace")

    static func trace(_ message: @autoclosure () -> String) {
        if tracing { print("[PlayerSwipe] \(message())") }
    }
    #endif
}

private struct PlayerPagePanAnchor: UIViewRepresentable {
    let enabled: Bool
    let routesAdditionalSwipes: Bool
    let layoutDirection: LayoutDirection
    let mode: PlayerPanRouting.Mode
    let excludedBounds: [(PlayerPanRouting.Exclusion, CGRect)]
    let route: (PlayerPagePan.Direction, CGPoint, UIWindow) -> PlayerPanAction?

    func makeUIView(context: Context) -> Anchor {
        Anchor(configuration: self)
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.update(self)
        view.attach()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.detach()
    }

    final class Anchor: UIView, UIGestureRecognizerDelegate {
        private let pan = PlayerPagePanGestureRecognizer()
        private var configuration: PlayerPagePanAnchor
        private weak var controller: UIViewController?
        private var action: PlayerPanAction?

        init(configuration: PlayerPagePanAnchor) {
            self.configuration = configuration
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.addTarget(self, action: #selector(handlePan))
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        func update(_ configuration: PlayerPagePanAnchor) {
            let needsReset = self.configuration.routesAdditionalSwipes != configuration.routesAdditionalSwipes
                || self.configuration.layoutDirection != configuration.layoutDirection
            #if DEBUG
            if self.configuration.enabled != configuration.enabled {
                PlayerPagePan.trace("enabled=\(configuration.enabled)")
            }
            #endif
            self.configuration = configuration
            if needsReset { pan.isEnabled = false }
            pan.isEnabled = configuration.enabled
        }

        func attach() {
            guard window != nil else { return }
            // Observe the viewport from its host so UIKit controls and SwiftUI share the same touch sequence.
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController,
                   let host = controller.viewIfLoaded, isDescendant(of: host) {
                    self.controller = controller
                    if pan.view !== host {
                        host.addGestureRecognizer(pan)
                        #if DEBUG
                        PlayerPagePan.trace("attached to \(type(of: host))")
                        #endif
                    }
                    return
                }
                responder = current.next
            }
        }

        func detach() {
            pan.view?.removeGestureRecognizer(pan)
            controller = nil
            let previous = action
            action = nil
            previous?.cancel()
        }

        private var hasPresentedOverlay: Bool {
            var presenter = controller
            while let current = presenter {
                if current.presentedViewController != nil { return true }
                presenter = current.parent
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // The page may still be rebounding. Its leading edge must not move the window's back zone.
            guard let window, pan.start == nil, bounds.contains(touch.location(in: self)),
                  let routing = PlayerPanRouting(
                    start: touch.location(in: window), viewport: window.bounds,
                    rightToLeft: configuration.layoutDirection == .rightToLeft,
                    enabled: configuration.enabled, mode: configuration.mode,
                    exclusions: configuration.excludedBounds.map { ($0.0, convert($0.1, to: window)) }
                  ) else { return false }
            if hasPresentedOverlay {
                #if DEBUG
                PlayerPagePan.trace("excluded presented overlay")
                #endif
                return false
            }
            var hitView = touch.view
            while let view = hitView {
                if view is ShortDramaAccessibleSlider || view is UISlider {
                    #if DEBUG
                    PlayerPagePan.trace("excluded slider")
                    #endif
                    return false
                }
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled,
                   (scroll.alwaysBounceHorizontal || scroll.contentSize.width > scroll.bounds.width + 0.5) {
                    #if DEBUG
                    PlayerPagePan.trace("excluded horizontal scroll")
                    #endif
                    return false
                }
                if view === pan.view { break }
                hitView = view.superview
            }
            pan.routing = routing
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            action = nil
            guard configuration.enabled, !hasPresentedOverlay, let window, let start = pan.start,
                  let direction = pan.routing?.lock(pan.travel), direction != .ignored
            else { return false }
            action = configuration.route(direction, start, window)
            #if DEBUG
            PlayerPagePan.trace("direction=\(direction) action=\(action?.kind.rawValue ?? "passthrough")")
            #endif
            return action != nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            guard configuration.enabled, let host = pan.view else { return false }
            return !(other is UIPanGestureRecognizer) && other.view === host
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            guard configuration.enabled, let host = pan.view, let view = other.view
            else { return false }

            // A cover has its own controller hierarchy. Identify the competing
            // stack through its recognizer, even when the player has no navigationController.
            var responder: UIResponder? = view
            while let current = responder {
                if let navigation = current as? UINavigationController {
                    if other === navigation.interactivePopGestureRecognizer { return true }
                    if #available(iOS 26.0, *), other === navigation.interactiveContentPopGestureRecognizer {
                        return true
                    }
                }
                responder = current.next
            }

            guard other is UIPanGestureRecognizer, !(other is PlayerPagePanGestureRecognizer) else { return false }
            // Zoom may install its dismissal pan above the content host. Let the player's
            // direction router decide first, only inside this presentation's own container.
            if host.isDescendant(of: view) {
                var owner = controller
                while let parent = owner?.parent { owner = parent }
                if let owner, owner.presentingViewController != nil,
                   let container = owner.presentationController?.containerView,
                   view === container || view.isDescendant(of: container) {
                    return true
                }
            }

            guard !(other is UIScreenEdgePanGestureRecognizer) else { return false }
            return view === host || view.isDescendant(of: host)
        }

        @objc private func handlePan() {
            guard let action else { return }
            let travel = action.component(of: pan.travel)
            switch pan.state {
            case .began:
                #if DEBUG
                PlayerPagePan.trace("began \(action.kind.rawValue)")
                #endif
                action.begin(travel)
            case .changed: action.update(travel)
            case .ended:
                self.action = nil
                #if DEBUG
                PlayerPagePan.trace("ended \(action.kind.rawValue)")
                #endif
                if configuration.enabled && !hasPresentedOverlay && action.canEnd(pan.travel) {
                    action.end(travel, action.component(of: pan.velocity(in: window)))
                } else {
                    action.cancel()
                }
            case .cancelled, .failed:
                self.action = nil
                #if DEBUG
                PlayerPagePan.trace("cancelled \(action.kind.rawValue)")
                #endif
                action.cancel()
            default: break
            }
        }
    }
}
