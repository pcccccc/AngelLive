import UIKit
import SharedAssets

@main @MainActor
private final class HaloTests: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = TestScene.self
        return configuration
    }
}

// 只注入触摸状态，刷新控件、偏移、占位、KVO 和动画均交给 UIKit。
private final class PullList: UICollectionView {
    var touching = false
    var pulling = false
    override var isTracking: Bool { touching || super.isTracking }
    override var isDragging: Bool { pulling || super.isDragging }
}

@MainActor
private final class TestScene: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        Task { @MainActor in
            let window = UIWindow(windowScene: scene as! UIWindowScene)
            var failures = await testBridge(window) ? 0 : 1
            for scenario in Scenario.allCases {
                let test = PullTest(scenario, window: window)
                for round in 1...3 {
                    if !(await test.run(round)) { failures += 1 }
                }
                test.detach()
            }
            print("UIKit: \(Scenario.allCases.count * 3) pulls + 1 bridge test, \(failures) failures")
            exit(failures == 0 ? 0 : 1)
        }
    }

    private func testBridge(_ window: UIWindow) async -> Bool {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        list.contentInsetAdjustmentBehavior = .never
        list.contentSize = CGSize(width: 400, height: 1600)
        list.contentInset.top = 166
        list.contentOffset.y = -166
        let bridge = AngelHaloRefreshBridge()
        let probe = AngelHaloRefreshProbeView()
        probe.bridge = bridge
        bridge.probe = probe
        probe.isRefreshing = false
        probe.reconcile()
        list.addSubview(probe)
        window.addSubview(list)
        defer { list.removeFromSuperview() }
        let control = UIRefreshControl()
        list.refreshControl = control
        list.layoutIfNeeded()
        probe.reconcile()
        let bound = bridge.scrollViewID == ObjectIdentifier(list)
        list.contentOffset.y = -256
        control.beginRefreshing()
        list.contentOffset.y = -list.adjustedContentInset.top
        bridge.beginRefreshing()
        let began = control.isRefreshing && probe.isRefreshing == true
        bridge.willComplete()
        let completing = probe.isCompleting
        bridge.endRefreshing()
        control.endRefreshing()
        list.setContentOffset(list.contentOffset, animated: false)
        try? await Task.sleep(for: .milliseconds(750))
        let restored = abs(list.contentOffset.y + 166) <= 0.5
        probe.removeFromSuperview()
        let detached = bridge.scrollViewID == nil
        list.addSubview(probe)
        let rebound = bridge.scrollViewID == ObjectIdentifier(list)
        let passed = bound && began && completing && restored && detached && rebound
        print("bridge first=\(bound) begin=\(began) complete=\(completing) y=\(list.contentOffset.y)",
              "detach=\(detached) reattach=\(rebound) \(passed ? "PASS" : "FAIL")")
        return passed
    }
}

private enum Scenario: CaseIterable {
    case network, immediate, held, tracking, interrupted, lateAttach, zeroInset, touchDuringCompletion
}

@MainActor
private final class PullTest {
    private let list = PullList(frame: CGRect(x: 0, y: 0, width: 400, height: 800),
                                collectionViewLayout: UICollectionViewFlowLayout())
    private let control = UIRefreshControl()
    private let decoration = AngelHaloRefreshControlDecoration()
    private let scenario: Scenario
    private let top: CGFloat
    private var requests = 0

    init(_ scenario: Scenario, window: UIWindow) {
        self.scenario = scenario
        top = scenario == .zeroInset ? 0 : 166
        list.contentInsetAdjustmentBehavior = .never
        list.alwaysBounceVertical = true
        list.refreshControl = control
        window.addSubview(list)
        if scenario != .lateAttach { decoration.attach(to: control, in: list) }
        // 冷启动先挂控件，首次布局才得到大标题顶位。
        list.contentInset.top = top
        list.contentOffset.y = -top
        list.layoutIfNeeded()
        control.addAction(UIAction { [weak self] _ in
            self?.requests += 1
            self?.decoration.update(isRefreshing: true)
        }, for: .valueChanged)
    }

    func detach() {
        decoration.detach()
        list.removeFromSuperview()
    }

    private func touch(for duration: Duration, dragging: Bool) {
        list.touching = true
        list.pulling = dragging
        Task { @MainActor [list] in
            try? await Task.sleep(for: duration)
            list.pulling = false
            list.touching = false
        }
    }

    func run(_ round: Int) async -> Bool {
        let first = round == 1
        list.contentOffset.y = -top - 90
        control.beginRefreshing()
        if first && scenario == .lateAttach {
            decoration.attach(to: control, in: list)
        }
        control.sendActions(for: .valueChanged)
        list.contentOffset.y = -list.adjustedContentInset.top
        let slotY = list.contentOffset.y
        let began = control.isRefreshing && slotY < -top
        if first && (scenario == .held || scenario == .tracking) {
            touch(for: .milliseconds(80), dragging: scenario == .held)
        }
        // 保留一次完整的线上节奏。其余用零展示时长验证即时返回的真实收尾顺序。
        let normalPacing = first && scenario == .touchDuringCompletion
        await AngelHaloRefreshPacing.run(
            scrollViewIDProvider: { self.decoration.pacingScrollViewID },
            minimumHoverDuration: normalPacing ? AngelHaloRefreshPacing.defaultMinimumHoverDuration : .zero,
            successCollapseDelay: normalPacing ? AngelHaloRefreshPacing.defaultSuccessCollapseDelay : .zero,
            onWillComplete: { outcome in
                self.decoration.notifyRefreshFinished(outcome: outcome)
                if normalPacing { self.touch(for: .milliseconds(640), dragging: false) }
            },
            operation: {
                if self.scenario == .network { try? await Task.sleep(for: .milliseconds(500 * round)) }
                return .success
            }
        )
        let endedDuringTouch = list.isTracking || list.isDragging
        decoration.prepareForNativeRetraction()
        control.endRefreshing()
        if first && scenario == .interrupted {
            // 同位写入会打断 UIKit 正在进行的滚动，且不保证后续还有偏移通知。
            list.setContentOffset(list.contentOffset, animated: false)
        }
        var previous = list.contentOffset.y
        var monotone = true
        for _ in 0..<50 {
            try? await Task.sleep(for: .milliseconds(16))
            let y = list.contentOffset.y
            if y < previous - 0.5 || y > -top + 0.5 { monotone = false }
            previous = y
        }
        let passed = began && requests == round && !endedDuringTouch && !control.isRefreshing
            && monotone && abs(previous + top) <= 0.5 && abs(list.adjustedContentInset.top - top) <= 0.5
            && decoration.haloView.physics.phase == .idle
        print("\(scenario) #\(round) slot=\(slotY) endDuringTouch=\(endedDuringTouch) y=\(previous)",
              "inset=\(list.adjustedContentInset.top) monotone=\(monotone) phase=\(decoration.haloView.physics.phase)",
              "actions=\(requests) \(passed ? "PASS" : "FAIL")")
        fflush(nil)
        return passed
    }
}
