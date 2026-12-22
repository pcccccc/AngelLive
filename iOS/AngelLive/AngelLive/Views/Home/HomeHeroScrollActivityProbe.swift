import SwiftUI
import UIKit

enum HomeHeroScrollEvent {
    case interacting(page: Int)
    case settled(page: Int)
    case autoplayFinished
    case layoutChanged
}

@MainActor
final class HomeHeroScrollViewport {
    @MainActor
    struct Layout: Equatable {
        let viewportWidth: CGFloat
        let pageCount: Int

        func centerX(in view: UIScrollView) -> CGFloat {
            pageCount == 3 ? view.bounds.width : 0
        }

        func matchesSize(of view: UIScrollView) -> Bool {
            let width = view.bounds.width
            return width > 0 && abs(width - viewportWidth) < 0.5
                && abs(view.contentSize.width - CGFloat(pageCount) * width) < 0.5
        }

        func isCentered(in view: UIScrollView) -> Bool {
            abs(view.contentOffset.x - centerX(in: view)) < 0.5
        }
    }

    private enum PendingAlignment {
        case layoutChanged
        case verifyCenter
    }

    private struct PageTurn {
        let startTime: CFTimeInterval
        let startX: CGFloat
        let endX: CGFloat
        let viewportWidth: CGFloat

        static let duration: CFTimeInterval = 0.78
        static let curve = UnitCurve.bezier(
            startControlPoint: UnitPoint(x: 0.76, y: 0),
            endControlPoint: UnitPoint(x: 0.24, y: 1)
        )
    }

    private weak var scrollView: UIScrollView?
    private weak var probe: HomeHeroScrollActivityView?
    private var displayLink: CADisplayLink?
    private var turn: PageTurn?
    private var interactionPage: Int?
    private var stationaryFrames = 0
    private var previousOffset: CGFloat = 0
    private var pendingAlignment: PendingAlignment?
    private var isActive = false

    var isProgrammaticScrolling: Bool { turn != nil }
    private var isAligningLayout: Bool { probe?.expectedLayout != nil && pendingAlignment != nil }

    fileprivate func attach(_ probe: HomeHeroScrollActivityView, to scrollView: UIScrollView) {
        self.probe = probe
        self.scrollView = scrollView
        previousOffset = scrollView.contentOffset.x
        layoutDidChange()
    }

    fileprivate func detach(_ probe: HomeHeroScrollActivityView) {
        guard self.probe === probe else { return }
        stopSampling()
        turn = nil
        interactionPage = nil
        pendingAlignment = nil
        self.probe = nil
        scrollView = nil
    }

    func setActive(_ active: Bool) {
        isActive = active
        if !active {
            stopSampling()
            turn = nil
            interactionPage = nil
        }
    }

    func startNextPage() -> Bool {
        synchronizeLayout()
        guard isActive, let scrollView, scrollView.bounds.width > 0,
              !isAligningLayout,
              !beginInteractionIfTouching(), !scrollView.isDecelerating,
              interactionPage == nil, !isProgrammaticScrolling,
              scrollView.contentSize.width > scrollView.bounds.width * 1.5 else { return false }
        let edges = pageEdges(in: scrollView)
        let endX = nextPageIsOnRight(in: scrollView) ? edges.upperBound : edges.lowerBound
        turn = PageTurn(startTime: CACurrentMediaTime(), startX: scrollView.contentOffset.x,
                        endX: endX, viewportWidth: scrollView.bounds.width)
        pendingAlignment = nil
        startSampling()
        return true
    }

    func centerPage() {
        turn = nil
        interactionPage = nil
        stationaryFrames = 0
        if let scrollView {
            if #available(iOS 17.4, *), scrollView.isDecelerating {
                scrollView.stopScrollingAndZooming()
            }
            alignCenter(in: scrollView)
        }
        // A new one/three-page layout may not have reached UIKit yet.
        pendingAlignment = .verifyCenter
        startSampling()
    }

    fileprivate func layoutDidChange() {
        if probe?.expectedLayout != nil {
            turn = nil
            interactionPage = nil
        }
        pendingAlignment = .layoutChanged
        startSampling()
    }

    // SwiftUI, the scroll bounds and the page stack can resize in different
    // frames. UIKit can also restore the old offset after all three agree.
    fileprivate func synchronizeLayout() {
        guard isActive, let scrollView, let layout = probe?.expectedLayout else { return }
        if pendingAlignment == nil {
            let idle = turn == nil && interactionPage == nil && !isTouching(scrollView)
            guard !layout.matchesSize(of: scrollView) || (idle && !layout.isCentered(in: scrollView)) else { return }
            layoutDidChange()
        }
        UIView.performWithoutAnimation { alignCenter(in: scrollView) }
    }

    private func pageEdges(in view: UIScrollView) -> ClosedRange<CGFloat> {
        // The stack uses viewport-wide pages with zero spacing and padding.
        // Its page origins stay fixed when UIKit changes the scroll insets.
        0...max(0, view.contentSize.width - view.bounds.width)
    }

    private func nextPageIsOnRight(in view: UIScrollView) -> Bool {
        // The probe sits at the HStack's logical trailing edge. Convert that edge
        // to native content coordinates, including SwiftUI's RTL mirroring.
        guard let probe else { return true }
        return probe.convert(CGPoint.zero, to: view).x > view.contentSize.width / 2
    }

    private func nearestPage(in view: UIScrollView) -> Int {
        let edges = pageEdges(in: view)
        let span = edges.upperBound - edges.lowerBound
        guard span > 0 else { return 1 }
        let fraction = min(max((view.contentOffset.x - edges.lowerBound) / span, 0), 1)
        let physical = Int((fraction * 2).rounded())
        return nextPageIsOnRight(in: view) ? physical : 2 - physical
    }

    private func alignCenter(in view: UIScrollView) {
        if let layout = probe?.expectedLayout {
            setOffset(layout.centerX(in: view), in: view)
            return
        }
        let edges = pageEdges(in: view)
        setOffset((edges.lowerBound + edges.upperBound) / 2, in: view)
    }

    private func setOffset(_ x: CGFloat, in view: UIScrollView) {
        if x != view.contentOffset.x {
            view.setContentOffset(CGPoint(x: x, y: view.contentOffset.y), animated: false)
        }
        previousOffset = view.contentOffset.x
    }

    private func isTouching(_ scrollView: UIScrollView) -> Bool {
        let pan = scrollView.panGestureRecognizer.state
        return scrollView.isTracking || scrollView.isDragging || pan == .began || pan == .changed
    }

    @discardableResult
    func beginInteractionIfTouching() -> Bool {
        guard isActive, let scrollView, !isAligningLayout, isTouching(scrollView) else { return false }
        recordInteraction(in: scrollView)
        startSampling()
        return true
    }

    private func recordInteraction(in view: UIScrollView) {
        turn = nil
        pendingAlignment = nil
        stationaryFrames = 0
        previousOffset = view.contentOffset.x
        let page = nearestPage(in: view)
        if interactionPage != page {
            interactionPage = page
            probe?.onEvent(.interacting(page: page))
        }
    }

    fileprivate func startSampling() {
        guard isActive, displayLink == nil, let probe else { return }
        let link = CADisplayLink(target: probe, selector: #selector(HomeHeroScrollActivityView.tick))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    private func stopSampling() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func sample() {
        guard let scrollView else { return }
        synchronizeLayout()
        if beginInteractionIfTouching() { return }

        if let pendingAlignment {
            switch pendingAlignment {
            case .layoutChanged:
                self.pendingAlignment = probe?.expectedLayout == nil ? nil : .verifyCenter
                probe?.onEvent(.layoutChanged)
            case .verifyCenter:
                // On iOS 17.0–17.3 UIKit has no explicit deceleration stop.
                // Keep the new window centered until the old momentum ends.
                if let layout = probe?.expectedLayout {
                    guard layout.matchesSize(of: scrollView), layout.isCentered(in: scrollView),
                          !isTouching(scrollView) else { return }
                } else {
                    UIView.performWithoutAnimation { alignCenter(in: scrollView) }
                }
                if !scrollView.isDecelerating {
                    self.pendingAlignment = nil
                    stopSampling()
                }
            }
            return
        }

        if let turn {
            if scrollView.bounds.width != turn.viewportWidth {
                self.turn = nil
                probe?.onEvent(.layoutChanged)
                return
            }
            let elapsed = CACurrentMediaTime() - turn.startTime
            if elapsed >= PageTurn.duration {
                setOffset(turn.endX, in: scrollView)
                self.turn = nil
                probe?.onEvent(.autoplayFinished)
            } else {
                let progress = PageTurn.curve.value(at: elapsed / PageTurn.duration)
                setOffset(turn.startX + (turn.endX - turn.startX) * progress, in: scrollView)
            }
            return
        }

        if scrollView.isDecelerating && (interactionPage != nil || probe?.expectedLayout == nil) {
            recordInteraction(in: scrollView)
        } else if previousOffset != scrollView.contentOffset.x {
            if probe?.expectedLayout == nil {
                recordInteraction(in: scrollView)
            } else {
                // A final native snap can follow deceleration. It is not a new drag.
                previousOffset = scrollView.contentOffset.x
                stationaryFrames = 0
            }
        } else if interactionPage != nil {
            stationaryFrames += 1
            if stationaryFrames >= 4 {
                let page = nearestPage(in: scrollView)
                interactionPage = nil
                stopSampling()
                probe?.onEvent(.settled(page: page))
            }
        } else {
            stopSampling()
        }
    }
}

/// Observes native paging without taking over the SwiftUI scroll delegate.
struct HomeHeroScrollActivityProbe: UIViewRepresentable {
    let viewport: HomeHeroScrollViewport
    let expectedLayout: HomeHeroScrollViewport.Layout?
    let onEvent: (HomeHeroScrollEvent) -> Void

    func makeUIView(context: Context) -> HomeHeroScrollActivityView {
        HomeHeroScrollActivityView(viewport: viewport, expectedLayout: expectedLayout, onEvent: onEvent)
    }

    func updateUIView(_ uiView: HomeHeroScrollActivityView, context: Context) {
        uiView.onEvent = onEvent
        uiView.expectedLayout = expectedLayout
    }

    static func dismantleUIView(_ uiView: HomeHeroScrollActivityView, coordinator: ()) {
        uiView.stopObserving()
    }
}

final class HomeHeroScrollActivityView: UIView {
    var onEvent: (HomeHeroScrollEvent) -> Void
    var expectedLayout: HomeHeroScrollViewport.Layout? {
        didSet {
            if expectedLayout != oldValue, scrollView != nil { viewport.layoutDidChange() }
        }
    }
    private let viewport: HomeHeroScrollViewport
    private weak var scrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?
    private var originalBounces = true
    private var originalContentInsetAdjustmentBehavior: UIScrollView.ContentInsetAdjustmentBehavior = .automatic

    init(viewport: HomeHeroScrollViewport, expectedLayout: HomeHeroScrollViewport.Layout?,
         onEvent: @escaping (HomeHeroScrollEvent) -> Void) {
        self.viewport = viewport
        self.expectedLayout = expectedLayout
        self.onEvent = onEvent
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            stopObserving()
            return
        }
        var ancestor = superview
        while let view = ancestor {
            if let enclosing = view as? UIScrollView {
                startObserving(enclosing)
                return
            }
            ancestor = view.superview
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if scrollView != nil { viewport.synchronizeLayout() }
    }

    private func startObserving(_ enclosing: UIScrollView) {
        guard enclosing !== scrollView else { return }
        stopObserving()
        scrollView = enclosing
        originalBounces = enclosing.bounces
        originalContentInsetAdjustmentBehavior = enclosing.contentInsetAdjustmentBehavior
        // The neighboring pages are the edges of the rendering window.
        enclosing.bounces = false
        enclosing.contentInsetAdjustmentBehavior = .never
        viewport.attach(self, to: enclosing)
        enclosing.panGestureRecognizer.addTarget(self, action: #selector(panChanged))
        offsetObservation = enclosing.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            // UIKit changes the scroll geometry on the main thread. Only wake
            // the next frame here, as SwiftUI may still be performing layout.
            MainActor.assumeIsolated { self?.viewport.startSampling() }
        }
        sizeObservation = enclosing.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
            guard change.oldValue?.width != change.newValue?.width else { return }
            MainActor.assumeIsolated { self?.viewport.layoutDidChange() }
        }
        if expectedLayout != nil {
            boundsObservation = enclosing.observe(\.bounds, options: [.old, .new]) { [weak self] _, change in
                guard change.oldValue?.width != change.newValue?.width else { return }
                MainActor.assumeIsolated { self?.viewport.layoutDidChange() }
            }
        }
    }

    func stopObserving() {
        offsetObservation = nil
        sizeObservation = nil
        boundsObservation = nil
        viewport.detach(self)
        if let scrollView {
            scrollView.panGestureRecognizer.removeTarget(self, action: #selector(panChanged))
            scrollView.bounces = originalBounces
            scrollView.contentInsetAdjustmentBehavior = originalContentInsetAdjustmentBehavior
        }
        scrollView = nil
    }

    @objc private func panChanged() {
        viewport.beginInteractionIfTouching()
        viewport.startSampling()
    }

    @objc fileprivate func tick() {
        viewport.sample()
    }
}
