#if os(iOS)
import UIKit

/// 纯 UIKit 120Hz 驱动的原生 `UIRefreshControl` 装饰器：
/// - 居中附着在原生 `UIRefreshControl` 槽位内，隐藏系统灰菊花但不留 60pt 透明空洞；
/// - 由系统自动锚定在大标题、`.searchable` 搜索框与 Liquid Glass 导航栏正下方，绝不压字；
/// - 通过 KVO 同步监听 `UIScrollView.contentOffset`、`adjustedContentInset` 与 `panGestureRecognizer.state`，
///   关闭隐式动画，实现 120Hz 1:1 跟手、零 `Task.yield()` 跨帧延迟。
@MainActor
public final class AngelHaloRefreshControlDecoration {
    private weak var refreshControl: UIRefreshControl?
    private weak var scrollView: UIScrollView?
    private var originalTint: UIColor?
    private var originalZPosition: CGFloat?
    private var offsetObservation: NSKeyValueObservation?
    private var insetObservation: NSKeyValueObservation?
    private var panStateObservation: NSKeyValueObservation?
    private var subviewsObservation: NSKeyValueObservation?
    private var constraints: [NSLayoutConstraint] = []
    private var lastReportedRefreshing = false
    private var isExternalRefreshing = false

    public let haloView = AngelHaloRefreshView()

    public var themeAccentProvider: (() -> AngelHaloColorRGBA?)? {
        didSet { haloView.themeAccentProvider = themeAccentProvider }
    }

    public var overBrightContent: Bool = false {
        didSet { haloView.overBrightContent = overBrightContent }
    }

    public var hasNewlyLiveProvider: (() -> Bool)?

    public init() {}

    isolated deinit {
        detach()
    }

    /// 绑定到指定 `UIScrollView` 及其 `UIRefreshControl`（原生 UIKit 控制器与 SwiftUI 探针共用）。
    public func attach(
        to control: UIRefreshControl,
        in scrollView: UIScrollView,
        isRefreshing: Bool = false
    ) {
        let controlChanged = refreshControl !== control
        let scrollChanged = self.scrollView !== scrollView

        if controlChanged || scrollChanged {
            detach()
            refreshControl = control
            self.scrollView = scrollView
            originalTint = control.tintColor
            originalZPosition = control.layer.zPosition
            control.tintColor = .clear
            control.clipsToBounds = false
            control.layer.zPosition = 1000

            haloView.translatesAutoresizingMaskIntoConstraints = false
            haloView.themeAccentProvider = themeAccentProvider
            haloView.overBrightContent = overBrightContent
            control.addSubview(haloView)
            constraints = [
                haloView.centerXAnchor.constraint(equalTo: control.centerXAnchor),
                haloView.centerYAnchor.constraint(equalTo: control.centerYAnchor),
                haloView.widthAnchor.constraint(equalToConstant: AngelHaloRefreshView.canvasSize.width),
                haloView.heightAnchor.constraint(equalToConstant: AngelHaloRefreshView.canvasSize.height)
            ]
            NSLayoutConstraint.activate(constraints)
            hideSystemSpinnerSubviews(in: control)

            offsetObservation = scrollView.observe(\.contentOffset, options: [.initial, .new]) { [weak self] sv, _ in
                MainActor.assumeIsolated {
                    self?.syncPullMetrics(from: sv)
                }
            }
            insetObservation = scrollView.observe(\.adjustedContentInset, options: [.new]) { [weak self] sv, _ in
                MainActor.assumeIsolated {
                    self?.syncPullMetrics(from: sv)
                }
            }
            panStateObservation = scrollView.panGestureRecognizer.observe(\.state, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let sv = self.scrollView else { return }
                    self.syncPullMetrics(from: sv)
                }
            }
            subviewsObservation = control.observe(\.bounds, options: [.new]) { [weak self] ctrl, _ in
                MainActor.assumeIsolated {
                    self?.hideSystemSpinnerSubviews(in: ctrl)
                }
            }
        }

        update(isRefreshing: isRefreshing)
    }

    /// 同步外部刷新态（如 `.refreshable` 或 `UIRefreshControl` 开始/结束刷新）。
    public func update(isRefreshing: Bool, hasNewlyLiveRooms: Bool? = nil) {
        isExternalRefreshing = isRefreshing
        let effectiveRefreshing = isRefreshing || (refreshControl?.isRefreshing == true)
        if effectiveRefreshing && !lastReportedRefreshing {
            lastReportedRefreshing = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haloView.beginRefreshing()
            CATransaction.commit()
        } else if !effectiveRefreshing && lastReportedRefreshing {
            lastReportedRefreshing = false
            let newlyLive = hasNewlyLiveRooms ?? hasNewlyLiveProvider?() ?? false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haloView.endRefreshing(hasNewlyLiveRooms: newlyLive)
            CATransaction.commit()
        }
    }

    /// 显式通知刷新完成并触发横闪飞升（适合在调用 `endRefreshing()` 之前传入业务信号）。
    public func notifyRefreshFinished(hasNewlyLiveRooms: Bool) {
        isExternalRefreshing = false
        if lastReportedRefreshing {
            lastReportedRefreshing = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haloView.endRefreshing(hasNewlyLiveRooms: hasNewlyLiveRooms)
            CATransaction.commit()
        }
    }

    public func detach() {
        offsetObservation = nil
        insetObservation = nil
        panStateObservation = nil
        subviewsObservation = nil
        if let control = refreshControl {
            control.tintColor = originalTint
            if let originalZPosition {
                control.layer.zPosition = originalZPosition
            }
            restoreSystemSpinnerSubviews(in: control)
        }
        NSLayoutConstraint.deactivate(constraints)
        constraints.removeAll()
        haloView.removeFromSuperview()
        haloView.reset()
        refreshControl = nil
        scrollView = nil
        originalTint = nil
        originalZPosition = nil
        lastReportedRefreshing = false
        isExternalRefreshing = false
    }

    // MARK: - Private 120Hz Sync

    private func syncPullMetrics(from scrollView: UIScrollView) {
        guard let control = refreshControl else { return }
        if control.layer.zPosition < 1000 {
            control.layer.zPosition = 1000
        }
        hideSystemSpinnerSubviews(in: control)

        let controlIsRefreshing = control.isRefreshing
        let effectiveRefreshing = isExternalRefreshing || controlIsRefreshing
        if effectiveRefreshing != lastReportedRefreshing {
            update(isRefreshing: effectiveRefreshing)
            if effectiveRefreshing { return }
        }
        guard !lastReportedRefreshing else { return }

        // 仅去除系统安全区/导航栏调整，保留 UIRefreshControl 自身拉距。
        let systemTopAdjustment = scrollView.adjustedContentInset.top - scrollView.contentInset.top
        let pullDistance = max(0, -scrollView.contentOffset.y - systemTopAdjustment)
        let panState = scrollView.panGestureRecognizer.state
        let isDragging = scrollView.isDragging || panState == .began || panState == .changed

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        haloView.updatePull(distance: pullDistance, isDragging: isDragging)
        CATransaction.commit()
    }

    private func hideSystemSpinnerSubviews(in control: UIRefreshControl) {
        for subview in control.subviews where subview !== haloView {
            if subview.alpha > 0.001 {
                subview.alpha = 0
            }
        }
    }

    private func restoreSystemSpinnerSubviews(in control: UIRefreshControl) {
        for subview in control.subviews where subview !== haloView {
            subview.alpha = 1
        }
    }
}
#endif
