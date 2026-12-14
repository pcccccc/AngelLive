// Compile in the probe's file scope so tests can drive display frames without
// a window or an application. From the repo root with DEVELOPER_DIR selected:
// sdk=$(xcrun --sdk macosx --show-sdk-path)
// support="$sdk/System/iOSSupport"
// out=$(mktemp -d)
// cat iOS/AngelLive/AngelLive/FullUI/Views/Home/HomeHeroScrollActivityProbe.swift scripts/tests/HomeHeroScrollViewportTests.swift |
//   xcrun swiftc -parse-as-library -swift-version 6 -target "$(uname -m)-apple-ios17.0-macabi" -sdk "$sdk" \
//   -F "$support/System/Library/Frameworks" -I "$support/usr/include" -L "$support/usr/lib" - -o "$out/test" && "$out/test"
import UIKit

private extension HomeHeroScrollActivityView {
    func mount(in view: UIScrollView) {
        view.addSubview(self)
        startObserving(view)
    }
}

private extension HomeHeroScrollViewport {
    var isSampling: Bool { displayLink != nil }

    func advanceTurn(to fraction: Double) {
        guard let turn else { preconditionFailure("Expected a page turn") }
        self.turn = PageTurn(startTime: CACurrentMediaTime() - PageTurn.duration * fraction,
                             startX: turn.startX, endX: turn.endX, viewportWidth: turn.viewportWidth)
        sample()
    }
}

// UIKit owns geometry, offset, KVO and coordinate conversion. Only the input
// phases are driven explicitly so every frame can be checked synchronously.
private final class PagingScrollView: UIScrollView {
    var testDragging = false
    var testDecelerating = false
    override var isDragging: Bool { testDragging }
    override var isDecelerating: Bool { testDecelerating }
}

@main @MainActor
private enum HomeHeroScrollViewportTests {
    static func main() {
        let view = PagingScrollView(frame: CGRect(x: 0, y: 0, width: 834, height: 300))
        view.contentSize = CGSize(width: 2502, height: 300)
        let viewport = HomeHeroScrollViewport()
        var interacted = false
        var settled: [Int] = []
        var autoplayCount = 0
        let probe = HomeHeroScrollActivityView(
            viewport: viewport, expectedLayout: .init(viewportWidth: 834, pageCount: 3)
        ) { event in
            switch event {
            case .layoutChanged: viewport.centerPage()
            case .interacting: interacted = true
            case .settled(let page):
                settled.append(page)
                viewport.centerPage()
            case .autoplayFinished:
                autoplayCount += 1
                viewport.centerPage()
            }
        }
        probe.mount(in: view)
        defer { probe.stopObserving() }
        viewport.setActive(true)
        viewport.centerPage()

        func frame() {
            precondition(viewport.isSampling, "Premature end of sampling")
            probe.tick()
        }
        func verifyRest(at x: CGFloat) {
            frame()
            if viewport.isSampling { frame() }
            precondition(!viewport.isSampling && view.contentOffset.x == x)
        }
        verifyRest(at: 834)

        // Bounds arrive first. Do not derive a midpoint from the stale stack.
        view.bounds.size.width = 1210
        precondition(viewport.isSampling)
        probe.expectedLayout = .init(viewportWidth: 1210, pageCount: 3)
        for _ in 0..<4 {
            view.contentOffset.x = 834
            frame()
            precondition(view.contentOffset.x == 1210)
        }
        precondition(!viewport.startNextPage())
        view.contentSize.width = 3630
        verifyRest(at: 1210)

        // Reverse rotation. SwiftUI's expected width arrives last.
        view.contentSize.width = 2502
        for _ in 0..<4 { frame() }
        view.bounds.size.width = 834
        for _ in 0..<4 { frame() }
        probe.expectedLayout = .init(viewportWidth: 834, pageCount: 3)
        verifyRest(at: 834)

        // Stack arrives first. The system may restore the old offset after
        // all three widths agree, without another size notification.
        view.contentSize.width = 3630
        probe.expectedLayout = .init(viewportWidth: 1210, pageCount: 3)
        for _ in 0..<4 { frame() }
        view.bounds.size.width = 1210
        verifyRest(at: 1210)
        view.contentOffset.x = 834
        verifyRest(at: 1210)
        view.contentOffset.x = 0
        verifyRest(at: 1210)

        // Open and close the sidebar, alternating update order every frame.
        let widths: [CGFloat] = [1128, 1010, 930, 987, 1078, 1210]
        for (step, width) in widths.enumerated() {
            probe.expectedLayout = .init(viewportWidth: width, pageCount: 3)
            if step.isMultiple(of: 2) {
                view.contentSize.width = 3 * width
                view.bounds.size.width = width
            } else {
                view.bounds.size.width = width
                view.contentSize.width = 3 * width
            }
            probe.layoutSubviews()
            precondition(view.contentOffset.x == width)
            frame()
        }
        verifyRest(at: 1210)

        // Resize mid-turn. Neither a new banner nor a gesture should commit.
        probe.frame.origin.x = view.contentSize.width
        precondition(viewport.startNextPage())
        viewport.advanceTurn(to: 0.5)
        precondition(view.contentOffset.x > 1210 && view.contentOffset.x < 2420)
        view.bounds.size.width = 1280
        precondition(!viewport.isProgrammaticScrolling)
        probe.expectedLayout = .init(viewportWidth: 1280, pageCount: 3)
        view.contentSize.width = 3840
        view.testDecelerating = true
        for _ in 0..<4 { frame() }
        view.testDecelerating = false
        verifyRest(at: 1280)
        precondition(!interacted && settled.isEmpty && autoplayCount == 0)

        // A drag still owns its offset through deceleration.
        for page in [2, 0] {
            view.testDragging = true
            precondition(viewport.beginInteractionIfTouching())
            view.contentOffset.x = page == 2 ? 2200 : 360
            frame()
            view.testDragging = false
            view.testDecelerating = true
            view.contentOffset.x = CGFloat(page) * 1280
            frame()
            view.testDecelerating = false
            for _ in 0..<4 { frame() }
            verifyRest(at: 1280)
        }
        precondition(interacted && settled == [2, 0])

        // Height-only refresh does not interrupt a turn. Single-page feeds
        // are anchored at zero and do not autoplay.
        precondition(viewport.startNextPage())
        view.bounds.size.height += 40
        view.contentSize.height += 40
        viewport.advanceTurn(to: 1)
        verifyRest(at: 1280)
        precondition(autoplayCount == 1)
        probe.expectedLayout = .init(viewportWidth: 1280, pageCount: 1)
        frame()
        view.contentSize.width = 1280
        verifyRest(at: 0)
        precondition(!viewport.startNextPage() && settled == [2, 0])
        probe.expectedLayout = .init(viewportWidth: 1280, pageCount: 3)
        view.contentSize.width = 3840.5
        for _ in 0..<4 { frame() }
        view.contentSize.width = 3840
        verifyRest(at: 1280)
        print("Passed bounds-first, stack-first, late offset, sidebar, interrupted turn, both swipes, height change and single page")
    }
}
