import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Gives this screen's touches priority over specific native pop gestures without
/// changing the navigation controller's recognizers, delegates or enabled state.
final class NavigationPopGestureBlocker: UIGestureRecognizer {
    private weak var navigation: UINavigationController?
    private let blocksEdge: Bool
    private let blocksTouch: (UIView?) -> Bool

    init(blocksEdge: Bool, blocksTouch: @escaping (UIView?) -> Bool) {
        self.blocksEdge = blocksEdge
        self.blocksTouch = blocksTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    func attach(to host: UIView, in navigation: UINavigationController) {
        self.navigation = navigation
        if view !== host { host.addGestureRecognizer(self) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        state = blocksTouch(touches.first?.view) ? .recognized : .failed
    }

    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        guard let navigation else { return false }
        if blocksEdge, other === navigation.interactivePopGestureRecognizer { return true }
        if #available(iOS 26.0, *) { return other === navigation.interactiveContentPopGestureRecognizer }
        return false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Attached to the pushed player's stack entry. A touch on the source list cannot reach it.
private struct PushedPlayerNavigationGestures: UIViewControllerRepresentable {
    let returnPreview: RoomPlayerReturnPreview?

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.returnPreview = returnPreview
        controller.attachIfVisible()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.returnPreview?.endNonAnimatedPopIfDetached()
        controller.detach()
    }

    final class Controller: UIViewController {
        private let blocker = NavigationPopGestureBlocker(blocksEdge: true) { _ in true }
        weak var returnPreview: RoomPlayerReturnPreview?

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            attachIfVisible()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachIfVisible()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            returnPreview?.endNonAnimatedPopIfDetached()
            detach()
        }

        func attachIfVisible() {
            guard let marker = viewIfLoaded, marker.window != nil, let navigationController,
                  let entry = navigationController.topViewController, entry !== navigationController.viewControllers.first,
                  let host = entry.viewIfLoaded, marker.isDescendant(of: host) else { return }
            // Before SwiftUI supported the status bar placement, the status bar
            // followed the pushed controller's traits. Only this entry owns them.
            if #unavailable(iOS 27.0), entry.overrideUserInterfaceStyle != .dark {
                entry.overrideUserInterfaceStyle = .dark
                entry.setNeedsStatusBarAppearanceUpdate()
            }
            blocker.attach(to: host, in: navigationController)
            returnPreview?.pushedEntry = entry
        }

        func detach() { blocker.view?.removeGestureRecognizer(blocker) }
    }
}

extension View {
    func playerHandlesNavigationBack(returnPreview: RoomPlayerReturnPreview? = nil) -> some View {
        background {
            PushedPlayerNavigationGestures(returnPreview: returnPreview)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}
