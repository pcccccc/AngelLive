//
//  LiveRoomNavigationState.swift
//  AngelLive
//
//  管理直播间卡片的导航状态，解决 PiP 背景/前台切换时导航状态丢失的问题
//

import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import SharedAssets

/// Each presentation owns its destination and source until the container releases it.
struct RoomPlayerRoute: Identifiable, Hashable {
    let id = UUID()
    let room: LiveModel
    let animation: RoomEntryAnimation
    let opensShortDramaHistory: Bool
    let sourceID: String
    let category: RoomSwitcherCategory
    let returnPreview: RoomPlayerReturnPreview?
    let zoomTarget = RoomPlayerZoomTarget()

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@Observable
final class LiveRoomNavigationState {
    private var route: RoomPlayerRoute?
    @ObservationIgnored private var cover = RoomPlayerCoverLifecycle()
    @ObservationIgnored private var zoomRouteOwner: UUID?
    @ObservationIgnored fileprivate var animateCoverDismissal = true
    let returnSource = RoomPlayerReturnSource()

    func navigate(
        to room: LiveModel,
        category: RoomSwitcherCategory = .init(),
        transitionSourceID: String? = nil,
        opensShortDramaHistory: Bool = false,
        hasNavigationStack: Bool = true
    ) {
        // Replacing an active cover queues another UIKit presentation before its zoom can finish.
        guard route?.animation != .zoom, !cover.isDismissing else { return }
        animateCoverDismissal = true
        let animation: RoomEntryAnimation
        if #available(iOS 18.0, *) {
            animation = hasNavigationStack ? GeneralSettingModel().roomEntryAnimation : .zoom
        } else {
            animation = hasNavigationStack ? .push : .zoom
        }
        zoomRouteOwner = animation == .zoom ? cover.hostID : nil
        route = RoomPlayerRoute(
            room: room, animation: animation, opensShortDramaHistory: opensShortDramaHistory,
            sourceID: transitionSourceID ?? room.id,
            category: category,
            returnPreview: animation == .push ? (route?.returnPreview ?? returnSource.capture()) : nil
        )
    }

    fileprivate func presentation(for animation: RoomEntryAnimation) -> RoomPlayerPresentation<RoomPlayerRoute> {
        presentation(for: route?.animation == animation ? route : nil)
    }

    fileprivate func presentation(for item: RoomPlayerRoute?) -> RoomPlayerPresentation<RoomPlayerRoute> {
        RoomPlayerPresentation(
            id: item?.id,
            current: { self.route },
            prepareNonAnimatedDismiss: item?.returnPreview?.beginNonAnimatedPop
        ) { transaction in
            if let item, item.animation == .zoom {
                _ = self.cover.beginDismissal(item.id)
                self.animateCoverDismissal = !transaction.disablesAnimations
            }
            withTransaction(transaction) { self.route = nil }
        }
    }

    fileprivate var zoomRoute: RoomPlayerRoute? {
        route?.animation == .zoom ? route : nil
    }

    fileprivate var allowsZoomTransitionSource: Bool { animateCoverDismissal }

    fileprivate func attachCoverHost(_ hostID: UUID) {
        cover.attach(hostID)
    }

    fileprivate func canPresentCover(_ presentation: RoomPlayerCoverLifecycle.Presentation) -> Bool {
        guard cover.hostID == presentation.hostID, zoomRoute?.id == presentation.routeID,
              zoomRouteOwner == nil || zoomRouteOwner == presentation.hostID else { return false }
        zoomRouteOwner = presentation.hostID
        return true
    }

    fileprivate func finishCover(_ presentation: RoomPlayerCoverLifecycle.Presentation) {
        guard cover.hostID == presentation.hostID else { return }
        if zoomRoute?.id == presentation.routeID, zoomRouteOwner == presentation.hostID {
            route = nil
        } else if cover.dismissing != presentation {
            return
        }
        zoomRouteOwner = nil
        cover.finish(presentation)
        animateCoverDismissal = true
    }

    fileprivate func detachCoverHost(_ hostID: UUID) {
        if cover.detach(hostID) { animateCoverDismissal = true }
        if zoomRouteOwner == hostID {
            zoomRouteOwner = nil
            if zoomRoute != nil { route = nil }
        }
    }
}

@MainActor
final class RoomPlayerReturnPreview {
    let view: UIView
    let size: CGSize
    weak var pushedEntry: UIViewController?
    private var restoresAnimations = false

    var activeNavigationController: UINavigationController? {
        guard let pushedEntry, let navigation = pushedEntry.navigationController,
              navigation.topViewController === pushedEntry,
              navigation.viewControllers.first !== pushedEntry,
              navigation.transitionCoordinator == nil else { return nil }
        return navigation
    }

    init?(window: UIWindow) {
        guard let snapshot = window.snapshotView(afterScreenUpdates: false) else { return nil }
        view = snapshot
        size = window.bounds.size
    }

    /// NavigationStack owns the pop. UIKit only needs to skip its second slide.
    func beginNonAnimatedPop() {
        guard !restoresAnimations, activeNavigationController != nil, UIView.areAnimationsEnabled else { return }
        restoresAnimations = true
        UIView.setAnimationsEnabled(false)

        // TimelineView can finish during a view update, before SwiftUI reconciles the stack.
        // Keep this main-actor owner alive across that commit even if clearing the route
        // releases the preview before the controller reports its detachment.
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                self.endNonAnimatedPop()
            }
        }
    }

    func endNonAnimatedPopIfDetached() {
        guard restoresAnimations else { return }
        if pushedEntry == nil || pushedEntry?.navigationController == nil {
            endNonAnimatedPop()
        }
    }

    private func endNonAnimatedPop() {
        guard restoresAnimations else { return }
        restoresAnimations = false
        UIView.setAnimationsEnabled(true)
    }
}

@MainActor
final class RoomPlayerReturnSource {
    fileprivate weak var view: UIView?

    func capture() -> RoomPlayerReturnPreview? {
        guard let window = view?.window else { return nil }
        return RoomPlayerReturnPreview(window: window)
    }
}

private struct RoomPlayerReturnSourceAnchor: UIViewRepresentable {
    let source: RoomPlayerReturnSource

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        source.view = view
    }
}

extension View {
    func roomPlayerReturnSource(_ source: RoomPlayerReturnSource?) -> some View {
        background {
            if let source {
                RoomPlayerReturnSourceAnchor(source: source)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }

    func roomPlayerPushDestination<Destination: View>(
        _ navigationState: LiveRoomNavigationState,
        @ViewBuilder destination: @escaping (RoomPlayerRoute) -> Destination
    ) -> some View {
        roomPlayerReturnSource(navigationState.returnSource)
            .navigationDestination(item: navigationState.presentation(for: .push).item) { route in
                destination(route)
                    .playerHandlesNavigationBack(returnPreview: route.returnPreview)
                    .environment(\.roomPlayerPushed, true)
                    .environment(\.roomPlayerReturnPreview, route.returnPreview)
                    .environment(\.roomPlayerSwipeAction, navigationState.presentation(for: route).swipeAction)
            }
    }

    func roomPlayerZoomCover<Destination: View>(
        _ navigationState: LiveRoomNavigationState,
        namespace: Namespace.ID,
        @ViewBuilder destination: @escaping (RoomPlayerRoute) -> Destination
    ) -> some View {
        modifier(RoomPlayerZoomCover(navigationState: navigationState, namespace: namespace, destination: destination))
    }
}

private struct RoomPlayerZoomCover<Destination: View>: ViewModifier {
    let navigationState: LiveRoomNavigationState
    let namespace: Namespace.ID
    let destination: (RoomPlayerRoute) -> Destination
    private var environment = RoomPlayerEnvironment()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.supportDiagnosticsEnabled) private var supportDiagnosticsEnabled

    func body(content: Content) -> some View {
        let models = environment.models
        content.background {
            RoomPlayerCoverPresenter(navigationState: navigationState, route: navigationState.zoomRoute,
                                     namespace: namespace, reduceMotion: reduceMotion,
                                     scene: .init(phase: scenePhase, locale: locale, layoutDirection: layoutDirection,
                                                  supportDiagnosticsEnabled: supportDiagnosticsEnabled)) { route in
                AnyView(models.inject(into: destination(route))
                    .installToast(position: .top)
                    .arcLoadingStyle()
                    .environment(\.roomPlayerPushed, false)
                    .environment(\.roomPlayerSwipeAction, navigationState.presentation(for: route).swipeAction))
            }
            .id(ObjectIdentifier(navigationState))
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
}

/// The hosting boundary must reuse the scene's models, in particular its history.
struct RoomPlayerEnvironment: DynamicProperty {
    @Environment(AppFavoriteModel.self) private var favoriteModel: AppFavoriteModel?
    @Environment(HistoryModel.self) private var historyModel: HistoryModel?
    @Environment(PluginAvailabilityService.self) private var pluginAvailability: PluginAvailabilityService?

    var models: Models {
        Models(favorite: favoriteModel, history: historyModel, availability: pluginAvailability)
    }

    struct Models {
        let favorite: AppFavoriteModel?
        let history: HistoryModel?
        let availability: PluginAvailabilityService?

        func inject<Content: View>(into content: Content) -> some View {
            content.environment(favorite).environment(history).environment(availability)
        }
    }
}

private struct RoomPlayerSceneValues: Equatable {
    let phase: ScenePhase
    let locale: Locale
    let layoutDirection: LayoutDirection
    let supportDiagnosticsEnabled: Bool
}

/// Keep the modal synchronized with its SwiftUI scene even when UIKit owns the presentation.
@Observable
private final class RoomPlayerCoverRootContext {
    var scene: RoomPlayerSceneValues

    init(_ scene: RoomPlayerSceneValues) { self.scene = scene }
}

private struct RoomPlayerCoverRoot: View {
    let content: AnyView
    let context: RoomPlayerCoverRootContext
    let onClose: () -> Void

    var body: some View {
        Group {
            if #available(iOS 27.1, *) {
                NavigationStack {
                    content
                        .containerBackground(.clear, for: .navigation)
                        .modifier(LiveRoomSideNavigationBar(onClose: onClose))
                }
                .environment(\.colorScheme, .dark)
            } else {
                content
            }
        }
        .environment(\.scenePhase, context.scene.phase)
        .environment(\.locale, context.scene.locale)
        .environment(\.layoutDirection, context.scene.layoutDirection)
        .supportDiagnosticsEnabled(context.scene.supportDiagnosticsEnabled)
    }
}

/// Only the live player contributes a value. Other room destinations keep their own controls.
struct LiveRoomFullscreenPreference: PreferenceKey {
    static let defaultValue: Bool? = nil

    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        if let next = nextValue() { value = next }
    }
}

@available(iOS 27.1, *)
private struct LiveRoomSideNavigationBar: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    @State private var livePlayerIsFullscreen: Bool?
    let onClose: (() -> Void)?

    func body(content: Content) -> some View {
        let showsBar = verticalEdge != nil && livePlayerIsFullscreen == false
        content
            .onPreferenceChange(LiveRoomFullscreenPreference.self) { livePlayerIsFullscreen = $0 }
            .navigationBarBackButtonHidden(!showsBar)
            .toolbarColorScheme(showsBar ? .dark : nil, for: .navigationBar)
            .toolbar(showsBar ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                if showsBar, let onClose {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onClose) { Label("返回", systemImage: "chevron.backward") }
                    }
                }
            }
    }
}

/// The provider searches the presenter's current hierarchy on each transition,
/// including the return. A reused, detached, hidden or offscreen card is skipped.
struct RoomPlayerZoomSource: UIViewRepresentable {
    let id: String
    let namespace: Namespace.ID

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.id = id
        view.namespace = namespace
    }

    final class Anchor: UIView {
        var id: String?
        var namespace: Namespace.ID?

        static func resolve(in view: UIView, visibleIn region: CGRect, window: UIWindow,
                            id: String, namespace: Namespace.ID) -> UIView? {
            guard view.window === window, !view.isHidden, view.alpha > 0.01 else { return nil }
            let frame = view.convert(view.bounds, to: window)
            let visibleRegion = view.clipsToBounds ? region.intersection(frame) : region
            guard !visibleRegion.isEmpty else { return nil }
            if let anchor = view as? Anchor, anchor.id == id, anchor.namespace == namespace,
               !frame.isEmpty, visibleRegion.intersects(frame) {
                return anchor
            }
            for child in view.subviews.reversed() {
                if let anchor = resolve(in: child, visibleIn: visibleRegion, window: window, id: id, namespace: namespace) {
                    return anchor
                }
            }
            return nil
        }
    }
}

private struct RoomPlayerCoverPresenter: UIViewControllerRepresentable {
    let navigationState: LiveRoomNavigationState
    let route: RoomPlayerRoute?
    let namespace: Namespace.ID
    let reduceMotion: Bool
    let scene: RoomPlayerSceneValues
    let destination: (RoomPlayerRoute) -> AnyView

    func makeUIViewController(context: Context) -> Presenter {
        Presenter(navigationState: navigationState)
    }

    func updateUIViewController(_ presenter: Presenter, context: Context) {
        presenter.update(self)
    }

    static func dismantleUIViewController(_ presenter: Presenter, coordinator: ()) {
        presenter.detach()
    }

    final class Presenter: UIViewController {
        private let hostID = UUID()
        private let navigationState: LiveRoomNavigationState
        private var request: RoomPlayerCoverPresenter?
        private weak var player: PlayerHost?
        private var attached = true
        private var waitingForTransition = false
        private var waitingForDismissTransition = false
        private lazy var navigationPopBlocker = NavigationPopGestureBlocker(blocksEdge: true) { [weak self] _ in
            self?.blocksParentNavigationPop == true
        }

        private var blocksParentNavigationPop: Bool {
            guard attached else { return false }
            return request?.route != nil || player?.presentingViewController != nil
                || player?.isBeingPresented == true || player?.isBeingDismissed == true
        }

        init(navigationState: LiveRoomNavigationState) {
            self.navigationState = navigationState
            super.init(nibName: nil, bundle: nil)
            navigationState.attachCoverHost(hostID)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            reconcile()
        }

        func update(_ request: RoomPlayerCoverPresenter) {
            self.request = request
            Task { @MainActor [weak self] in self?.reconcile() }
        }

        private func reconcile() {
            guard attached, let request else { return }
            guard let route = request.route else {
                closePlayer(animated: navigationState.animateCoverDismissal)
                return
            }
            if let player {
                attachNavigationPopBlocker()
                if player.rootView.context.scene != request.scene { player.rootView.context.scene = request.scene }
                return
            }
            guard !waitingForTransition, let window = viewIfLoaded?.window, let parent else { return }

            let key = RoomPlayerCoverLifecycle.Presentation(hostID: hostID, routeID: route.id)
            guard navigationState.canPresentCover(key) else { return }
            if let transition = parent.transitionCoordinator {
                waitingForTransition = transition.animate(alongsideTransition: nil) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.waitingForTransition = false
                        self?.reconcile()
                    }
                }
                if waitingForTransition { return }
            }
            var ancestor: UIViewController? = parent
            while let controller = ancestor {
                if controller.presentedViewController != nil {
                    navigationState.finishCover(key)
                    return
                }
                ancestor = controller.parent
            }

            let navigationState = navigationState
            let root = RoomPlayerCoverRoot(content: request.destination(route), context: .init(request.scene)) {
                navigationState.presentation(for: route).swipeAction?(afterPreview: false)
            }
            let player = PlayerHost(rootView: root) { [weak self] in
                self?.detachNavigationPopBlocker()
                self?.player = nil
                self?.waitingForDismissTransition = false
                navigationState.finishCover(key)
            }
            self.player = player
            player.modalPresentationStyle = .overFullScreen
            player.view.backgroundColor = .clear
            if #available(iOS 18.0, *) {
                let namespace = request.namespace
                let options = UIViewController.Transition.ZoomOptions()
                options.dimmingColor = .clear
                // The player routes each pan to return, fullscreen, paging or controls.
                // Only programmatic entry and button dismissal use the native zoom.
                options.interactiveDismissShouldBegin = { _ in false }
                if !request.reduceMotion {
                    player.preferredTransition = .zoom(options: options) { [weak navigationState, weak window] context in
                        guard navigationState?.allowsZoomTransitionSource == true,
                              route.zoomTarget.matchesOpenedRoom(route.room.id), let window,
                              let root = context.sourceViewController.viewIfLoaded else { return nil }
                        return RoomPlayerZoomSource.Anchor.resolve(in: root, visibleIn: window.bounds, window: window,
                                                                   id: route.sourceID, namespace: namespace)
                    }
                }
            }
            attachNavigationPopBlocker()
            parent.present(player, animated: true) { [self, weak player] in
                // The presentation completion also runs when UIKit offers no coordinator.
                Task { @MainActor [self, weak player] in
                    if let player { self.retryCloseAfterPresentation(of: player) }
                }
            }
            if player.presentingViewController == nil && !player.isBeingPresented { player.finish() }
        }

        private func attachNavigationPopBlocker() {
            guard let navigation = (parent as? UINavigationController) ?? parent?.navigationController,
                  navigation.viewControllers.count > 1, let host = navigation.viewIfLoaded else {
                detachNavigationPopBlocker()
                return
            }
            navigationPopBlocker.attach(to: host, in: navigation)
        }

        private func detachNavigationPopBlocker() {
            navigationPopBlocker.view?.removeGestureRecognizer(navigationPopBlocker)
        }

        private func closePlayer(animated: Bool) {
            guard let player else {
                detachNavigationPopBlocker()
                return
            }
            if !animated {
                if #available(iOS 18.0, *) { player.preferredTransition = nil }
                player.viewIfLoaded?.isHidden = true
                player.viewIfLoaded?.isUserInteractionEnabled = false
            }
            guard !player.isBeingDismissed else { return }
            let actualPresenter = player.presentingViewController
            if player.isBeingPresented {
                guard !waitingForDismissTransition else { return }
                waitingForDismissTransition = true
                let transition = player.transitionCoordinator ?? actualPresenter?.transitionCoordinator
                _ = transition?.animate(alongsideTransition: nil) { [weak self, weak player] _ in
                    Task { @MainActor [weak self, weak player] in
                        if let player { self?.retryCloseAfterPresentation(of: player) }
                    }
                }
                return
            }
            guard let actualPresenter else {
                player.finish()
                return
            }
            guard actualPresenter.presentedViewController === player else { return }
            actualPresenter.dismiss(animated: animated) { player.finish() }
        }

        private func retryCloseAfterPresentation(of player: PlayerHost) {
            guard self.player === player, waitingForDismissTransition, !player.isBeingPresented else { return }
            waitingForDismissTransition = false
            if attached {
                reconcile()
            } else {
                closePlayer(animated: false)
            }
        }

        func detach() {
            attached = false
            request = nil
            detachNavigationPopBlocker()
            Task { @MainActor [self] in
                closePlayer(animated: false)
                navigationState.detachCoverHost(hostID)
            }
        }
    }

    final class PlayerHost: UIHostingController<RoomPlayerCoverRoot> {
        private var didClose: (() -> Void)?

        override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

        init(rootView: RoomPlayerCoverRoot, didClose: @escaping () -> Void) {
            self.didClose = didClose
            super.init(rootView: rootView)
            modalPresentationStyle = .fullScreen
            modalPresentationCapturesStatusBarAppearance = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            guard isBeingDismissed || presentingViewController == nil else { return }
            finish()
        }

        func finish() {
            let didClose = didClose
            self.didClose = nil
            didClose?()
        }
    }
}

/// The zoom cover stays in the window to reveal the live list during a back swipe.
/// Its UIKit controls and the system sheet (including the grabber) live in separate
/// presentation containers, outside the reach of SwiftUI's room accessibility traits.
struct RoomPlayerCoverSheetBoundary: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
    }

    final class Controller: UIViewController {
        private var undoIsolation: (() -> Void)?
        #if DEBUG
        private var trace: TouchTrace?
        #endif

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var sheet: UIViewController = self
            while let parent = sheet.parent { sheet = parent }
            #if DEBUG
            if trace == nil, ProcessInfo.processInfo.arguments.contains("-AngelLivePlayerSheetTrace") {
                trace = TouchTrace(sheet: sheet)
            }
            #endif
            guard undoIsolation == nil, let presentation = sheet.presentationController,
                  let player = presentation.presentingViewController as? RoomPlayerCoverPresenter.PlayerHost,
                  player.presentedViewController === sheet, let room = player.viewIfLoaded,
                  let container = presentation.containerView, !container.isDescendant(of: room), !(container is UIWindow)
            else { return }

            // A sheet's transition container asks its presentation controller whether
            // the current detent is modal. Override that decision for the lifetime of
            // this sheet, including the system grabber outside the hosted content.
            let restoreModal = overrideModality(of: presentation)

            // Hide only the independent cover branch. A shared ancestor would also
            // hide the sheet, and the live picture must remain visible underneath.
            var background = room
            if let cover = player.presentationController?.containerView, cover !== container,
               let parent = container.superview, cover.superview === parent,
               !(cover is UIWindow), room.isDescendant(of: cover) {
                background = cover
            }
            let hidesBackground = !background.accessibilityElementsHidden
            if hidesBackground { background.accessibilityElementsHidden = true }

            // Keep the switcher's explicit, undimmed dismiss backdrop interactive.
            let undimmed = (presentation as? UISheetPresentationController)?.largestUndimmedDetentIdentifier
            let blocksTouches = undimmed == nil && room.isUserInteractionEnabled
            if blocksTouches { room.isUserInteractionEnabled = false }
            undoIsolation = { [weak room, weak background] in
                if blocksTouches { room?.isUserInteractionEnabled = true }
                if hidesBackground { background?.accessibilityElementsHidden = false }
                restoreModal?()
            }
            #if DEBUG
            trace?.report("cover undimmed=\(undimmed != nil)")
            #endif
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }

        private func overrideModality(of presentation: UIPresentationController) -> (() -> Void)? {
            // Some sheet controllers implement only the block setter. Clearing our
            // override lets UIKit compute modality from the current detent again.
            let blockSetter = #selector(setter: presentation.accessibilityViewIsModalBlock)
            if presentation.responds(to: blockSetter) {
                presentation.accessibilityViewIsModalBlock = { true }
                return { [weak presentation] in
                    guard let presentation, presentation.responds(to: blockSetter) else { return }
                    presentation.accessibilityViewIsModalBlock = nil
                }
            }

            let setter = #selector(setter: presentation.accessibilityViewIsModal)
            guard presentation.responds(to: setter),
                  presentation.responds(to: #selector(getter: presentation.accessibilityViewIsModal)) else { return nil }
            let previous = presentation.accessibilityViewIsModal
            presentation.accessibilityViewIsModal = true
            return { [weak presentation] in
                guard let presentation, presentation.responds(to: setter) else { return }
                presentation.accessibilityViewIsModal = previous
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if isBeingDismissed || presentingViewController == nil { restore() }
        }

        func restore() {
            undoIsolation?()
            undoIsolation = nil
            #if DEBUG
            trace?.report("restored")
            if let trace { trace.view?.removeGestureRecognizer(trace) }
            trace = nil
            #endif
        }
    }

    #if DEBUG
    /// Observe UIKit's original hit target without recognizing or delaying any touches.
    private final class TouchTrace: UITapGestureRecognizer, UIGestureRecognizerDelegate {
        private weak var sheet: UIView?
        private weak var presenter: UIView?
        private weak var presentation: UIPresentationController?
        private weak var cover: UIView?

        init(sheet: UIViewController) {
            self.sheet = sheet.viewIfLoaded
            presenter = sheet.presentingViewController?.viewIfLoaded
            presentation = sheet.presentationController
            cover = sheet.presentingViewController?.presentationController?.containerView
            super.init(target: nil, action: nil)
            delegate = self
            sheet.viewIfLoaded?.window?.addGestureRecognizer(self)
            report("observing attached=\(view != nil)")
        }

        func report(_ event: String) {
            func flags(_ view: UIView?) -> String {
                guard let view else { return "absent" }
                return "modal=\(view.accessibilityViewIsModal),hidden=\(view.accessibilityElementsHidden),interactive=\(view.isUserInteractionEnabled)"
            }
            let container = presentation?.containerView
            let siblings = container?.superview != nil && cover?.superview === container?.superview && cover !== container
            print("[PlayerSheet] \(event) siblings=\(siblings) controllerModal=\(presentation?.accessibilityViewIsModal == true)"
                  + " playerContainer(\(flags(cover))) room(\(flags(presenter)))"
                  + " sheetContainer(\(flags(container))) sheet(\(flags(sheet)))")
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var target = touch.view
            var foundSwitch = false
            while let view = target {
                if view is UISwitch { foundSwitch = true }
                if view === sheet || view === presenter {
                    let role = view === presenter ? "presenter" : (foundSwitch ? "switch" : "sheet")
                    print("[PlayerSheet] hit=\(role)")
                    return false
                }
                target = view.superview
            }
            print("[PlayerSheet] hit=outside")
            return false
        }
    }
    #endif
}

// MARK: - Namespace 环境值

/// 用于在父视图和子视图之间共享 Namespace，实现 zoom 过渡动画
private struct RoomTransitionNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var roomTransitionNamespace: Namespace.ID? {
        get { self[RoomTransitionNamespaceKey.self] }
        set { self[RoomTransitionNamespaceKey.self] = newValue }
    }
}

// MARK: - Navigation State 环境值

private struct LiveRoomNavigationStateKey: EnvironmentKey {
    static let defaultValue: LiveRoomNavigationState? = nil
}

extension EnvironmentValues {
    @Entry var roomPlayerSwipeAction: RoomPlayerSwipeAction?
    @Entry var roomPlayerPushed = false
    @Entry var roomPlayerReturnPreview: RoomPlayerReturnPreview?

    var liveRoomNavigationState: LiveRoomNavigationState? {
        get { self[LiveRoomNavigationStateKey.self] }
        set { self[LiveRoomNavigationStateKey.self] = newValue }
    }
}

extension DetailPlayerView {
    @ViewBuilder
    func roomEntryTransition(_ animation: RoomEntryAnimation) -> some View {
        if #available(iOS 27.1, *), animation == .push {
            environment(\.roomPlayerPushed, true)
                .modifier(LiveRoomSideNavigationBar(onClose: nil))
        } else if animation == .push {
            environment(\.roomPlayerPushed, true)
                .navigationBarBackButtonHidden()
                .toolbar(.hidden, for: .navigationBar)
        } else {
            self
        }
    }
}
