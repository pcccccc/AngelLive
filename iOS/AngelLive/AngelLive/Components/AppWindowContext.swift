import SwiftUI
import UIKit
import Observation

/// Resolves window-dependent actions from the surface that owns them.
/// Keep the window weak and resolve its scene/screen at use time: folding can
/// move the same window to another display without recreating this context.
@MainActor
@Observable
final class AppWindowContext {
    private(set) weak var window: UIWindow?
    private(set) weak var hostViewController: UIViewController?

    var windowScene: UIWindowScene? { window?.windowScene }
    var screen: UIScreen? { windowScene?.screen }

    func attach(to view: UIView) {
        guard let window = view.window else { return }
        self.window = window
        var responder: UIResponder? = view
        while let current = responder {
            if let controller = current as? UIViewController {
                hostViewController = controller
                return
            }
            responder = current.next
        }
    }
}

private struct AppWindowContextKey: EnvironmentKey {
    static let defaultValue: AppWindowContext? = nil
}

private struct PlayerIsFullscreenKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PlayerUsesExpandedLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PlayerUsesInPlaceFullscreenKey: EnvironmentKey {
    static let defaultValue = false
}

nonisolated struct PlayerOrientationAction: Equatable {
    let roomID: String
    let playerID: ObjectIdentifier
    let contextID: ObjectIdentifier?
    let windowID: ObjectIdentifier?
    let perform: @MainActor (UIInterfaceOrientationMask) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.roomID == rhs.roomID && lhs.playerID == rhs.playerID
            && lhs.contextID == rhs.contextID && lhs.windowID == rhs.windowID
    }

    @MainActor func callAsFunction(_ orientation: UIInterfaceOrientationMask) { perform(orientation) }
}

extension EnvironmentValues {
    @Entry var playerOrientationAction: PlayerOrientationAction?
    // The player control builder accepts an escaping closure.
    var requestPlayerOrientation: (@MainActor (UIInterfaceOrientationMask) -> Void)? {
        playerOrientationAction?.perform
    }

    var appWindowContext: AppWindowContext? {
        get { self[AppWindowContextKey.self] }
        set { self[AppWindowContextKey.self] = newValue }
    }

    var playerIsFullscreen: Bool {
        get { self[PlayerIsFullscreenKey.self] }
        set { self[PlayerIsFullscreenKey.self] = newValue }
    }

    var playerUsesExpandedLayout: Bool {
        get { self[PlayerUsesExpandedLayoutKey.self] }
        set { self[PlayerUsesExpandedLayoutKey.self] = newValue }
    }

    var playerUsesInPlaceFullscreen: Bool {
        get { self[PlayerUsesInPlaceFullscreenKey.self] }
        set { self[PlayerUsesInPlaceFullscreenKey.self] = newValue }
    }
}

extension View {
    /// Install the owning window's context at the root of each presentation.
    func appWindowContext() -> some View {
        modifier(AppWindowContextModifier())
    }
}

private struct AppWindowContextModifier: ViewModifier {
    @State private var windowContext = AppWindowContext()

    func body(content: Content) -> some View {
        content
            .environment(\.appWindowContext, windowContext)
            .background {
                AppWindowProbe(windowContext: windowContext)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct AppWindowProbe: UIViewRepresentable {
    let windowContext: AppWindowContext

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.windowContext = windowContext
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.windowContext = windowContext
    }

    final class ProbeView: UIView {
        weak var windowContext: AppWindowContext?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Publish after SwiftUI's update. Keep the last attachment weakly
            // while disappearing so this page can restore its orientation policy.
            Task { @MainActor [weak self] in
                guard let self, self.window != nil else { return }
                self.windowContext?.attach(to: self)
            }
        }
    }
}
