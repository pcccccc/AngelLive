#if os(iOS)
import UIKit

/// 纯 UIKit 120Hz 驱动的原生 `UIRefreshControl` 装饰器：
/// - 居中附着在原生 `UIRefreshControl` 槽位内，隐藏系统灰菊花但不留 60pt 透明空洞；
/// - 由系统自动锚定在大标题、`.searchable` 搜索框与 Liquid Glass 导航栏正下方，绝不压字；
/// - 通过 KVO 同步监听 `UIScrollView.contentOffset`、`adjustedContentInset` 与 `panGestureRecognizer.state`，
///   关闭隐式动画，实现 120Hz 1:1 跟手、零 `Task.yield()` 跨帧延迟。
@MainActor
public final class AngelHaloRefreshControlDecoration: NSObject {
    private weak var refreshControl: UIRefreshControl?
    private weak var scrollView: UIScrollView?
    private var originalTint: UIColor?
    private var originalZPosition: CGFloat?
    private var offsetObservation: NSKeyValueObservation?
    private var insetObservation: NSKeyValueObservation?
    private var subviewsObservation: NSKeyValueObservation?
    private var constraints: [NSLayoutConstraint] = []
    private var centerYConstraint: NSLayoutConstraint?
    private var lastReportedRefreshing = false
    private var isExternalRefreshing = false
    private var wasDragging = false
    private var registeredActiveDrag = false
    private var didProgrammaticallyTrigger = false
    private var isPendingProgrammaticTrigger = false
    /// 已显式触发完成收尾动效，在 `UIRefreshControl` 真正结束刷新前禁止因 `control.isRefreshing == true`
    /// 重入 `.refreshing`，确保 0.04s 尾帧缓冲与列表回弹期间绝不闪回光环残影。
    private var isAwaitingRefreshControlEnd = false
    /// 记录上一帧原生 `UIRefreshControl.isRefreshing` 状态，用于精准捕捉 `endRefreshing()` 瞬间。
    private var lastControlRefreshing = false
    /// iOS 26/27 SwiftUI `List`（`.large` 大标题 + `.searchable`）在 `UIRefreshControl.endRefreshing()` 时
    /// 会先将 `contentOffset.y` 复位到 `-adjustedContentInset.top`，再叠加一次 `+60pt` 向上动画导致过冲折叠大标题。
    /// 在顶部收起窗口期内钳制向上过冲并取消多余滚动动画，用户一旦开始拖拽立即放行。
    private var retractTopAnchorY: CGFloat?
    private var retractStartOffsetY: CGFloat?
    private var retractStartTime: CFTimeInterval = 0
    private var retractGuardUntil: CFTimeInterval = 0
    private var didDriveSmoothRetract = false
    private var isClampingRetractOvershoot = false

    public let haloView = AngelHaloRefreshView()

    public var themeAccentProvider: (() -> AngelHaloColorRGBA?)? {
        didSet { haloView.themeAccentProvider = themeAccentProvider }
    }

    public var overBrightContent: Bool = false {
        didSet { haloView.overBrightContent = overBrightContent }
    }

    /// 垂直偏移量（pt）：默认 0 居中于原生 `UIRefreshControl` 槽位；
    /// 首页全屏透明导航栏场景可传入负偏移（如 `-50`）使光环精准悬浮在灵动岛正下方安全区中央，不落入 Hero 主视觉内部。
    public var verticalOffset: CGFloat = 0 {
        didSet {
            guard oldValue != verticalOffset else { return }
            centerYConstraint?.constant = verticalOffset
        }
    }

    public var hasNewlyLiveProvider: (() -> Bool)?

    public override init() {
        super.init()
    }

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
            control.layer.masksToBounds = false
            control.layer.zPosition = 1000

            haloView.translatesAutoresizingMaskIntoConstraints = false
            haloView.clipsToBounds = false
            haloView.layer.masksToBounds = false
            haloView.themeAccentProvider = themeAccentProvider
            haloView.overBrightContent = overBrightContent
            control.addSubview(haloView)
            let centerY = haloView.centerYAnchor.constraint(equalTo: control.centerYAnchor, constant: verticalOffset)
            centerYConstraint = centerY
            constraints = [
                haloView.centerXAnchor.constraint(equalTo: control.centerXAnchor),
                centerY,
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
            scrollView.panGestureRecognizer.addTarget(self, action: #selector(handlePanGesture(_:)))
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
        let controlRefreshing = refreshControl?.isRefreshing == true
        if !isRefreshing && !controlRefreshing && !isPendingProgrammaticTrigger {
            isAwaitingRefreshControlEnd = false
        }
        if isAwaitingRefreshControlEnd && !isRefreshing {
            return
        }
        let effectiveRefreshing = isRefreshing || isPendingProgrammaticTrigger || controlRefreshing
        if effectiveRefreshing && !lastReportedRefreshing {
            lastReportedRefreshing = true
            isAwaitingRefreshControlEnd = false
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

    /// 显式通知刷新完成并触发「丝带旋星」完成收尾（在调用 `endRefreshing()` 前预留完整 0.74s 播完再收起）。
    public func notifyRefreshFinished(hasNewlyLiveRooms: Bool) {
        isExternalRefreshing = false
        isAwaitingRefreshControlEnd = true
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
        subviewsObservation = nil
        if let scrollView {
            scrollView.panGestureRecognizer.removeTarget(self, action: #selector(handlePanGesture(_:)))
        }
        setRegisteredActiveDrag(false)
        if let control = refreshControl {
            control.tintColor = originalTint
            if let originalZPosition {
                control.layer.zPosition = originalZPosition
            }
            restoreSystemSpinnerSubviews(in: control)
        }
        NSLayoutConstraint.deactivate(constraints)
        constraints.removeAll()
        centerYConstraint = nil
        haloView.removeFromSuperview()
        haloView.reset()
        refreshControl = nil
        scrollView = nil
        originalTint = nil
        originalZPosition = nil
        lastReportedRefreshing = false
        lastControlRefreshing = false
        isExternalRefreshing = false
        wasDragging = false
        didProgrammaticallyTrigger = false
        isPendingProgrammaticTrigger = false
        isAwaitingRefreshControlEnd = false
        retractTopAnchorY = nil
        retractStartOffsetY = nil
        retractStartTime = 0
        retractGuardUntil = 0
        didDriveSmoothRetract = false
        isClampingRetractOvershoot = false
    }

    // MARK: - Private 120Hz Sync

    private func setRegisteredActiveDrag(_ active: Bool) {
        guard registeredActiveDrag != active else { return }
        registeredActiveDrag = active
        if active {
            AngelHaloDragCoordinator.shared.beginDrag()
        } else {
            AngelHaloDragCoordinator.shared.endDrag()
        }
    }

    @objc private func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
        guard let scrollView else { return }
        switch gesture.state {
        case .began, .changed:
            setRegisteredActiveDrag(true)
        case .ended, .cancelled, .failed:
            setRegisteredActiveDrag(false)
        default:
            break
        }
        syncPullMetrics(from: scrollView, explicitPanState: gesture.state)
    }

    private func syncPullMetrics(
        from scrollView: UIScrollView,
        explicitPanState: UIGestureRecognizer.State? = nil
    ) {
        guard let control = refreshControl else { return }
        if control.layer.zPosition < 1000 {
            control.layer.zPosition = 1000
        }
        if control.clipsToBounds {
            control.clipsToBounds = false
            control.layer.masksToBounds = false
        }
        hideSystemSpinnerSubviews(in: control)

        let panState = explicitPanState ?? scrollView.panGestureRecognizer.state
        let isPanEnded = panState == .ended || panState == .cancelled || panState == .failed
        let isDragging = !isPanEnded && (scrollView.isDragging || panState == .began || panState == .changed)
        setRegisteredActiveDrag(isDragging)

        let controlIsRefreshing = control.isRefreshing
        let now = CACurrentMediaTime()
        let controlJustEnded = lastControlRefreshing && !controlIsRefreshing
        lastControlRefreshing = controlIsRefreshing

        if isDragging {
            retractTopAnchorY = nil
            retractStartOffsetY = nil
            retractStartTime = 0
            retractGuardUntil = 0
            didDriveSmoothRetract = false
        } else if controlJustEnded {
            let restingOffsetY = -scrollView.adjustedContentInset.top
            if scrollView.contentOffset.y <= restingOffsetY + 2.0 {
                retractTopAnchorY = restingOffsetY
                retractStartOffsetY = scrollView.contentOffset.y
                retractStartTime = now
                retractGuardUntil = now + 0.65
                didDriveSmoothRetract = false
            }
        }

        if !isDragging,
           !controlIsRefreshing,
           !isClampingRetractOvershoot,
           let anchorY = retractTopAnchorY,
           now < retractGuardUntil {
            let currentY = scrollView.contentOffset.y
            let jumpedAbruptly: Bool = {
                guard !didDriveSmoothRetract,
                      let startY = retractStartOffsetY,
                      (now - retractStartTime) < 0.08,
                      anchorY - startY > 20.0 else { return false }
                return currentY - startY > 25.0 && currentY >= anchorY - 4.0
            }()

            if jumpedAbruptly, let startY = retractStartOffsetY {
                didDriveSmoothRetract = true
                isClampingRetractOvershoot = true
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: startY), animated: false)
                isClampingRetractOvershoot = false
                UIView.animate(
                    withDuration: 0.34,
                    delay: 0,
                    usingSpringWithDamping: 1.0,
                    initialSpringVelocity: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) { [weak scrollView] in
                    guard let scrollView, !scrollView.isDragging else { return }
                    scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: anchorY)
                }
            } else if currentY > anchorY + 0.25 {
                isClampingRetractOvershoot = true
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: anchorY), animated: false)
                isClampingRetractOvershoot = false
            }
        } else if now >= retractGuardUntil {
            retractTopAnchorY = nil
            retractStartOffsetY = nil
            retractStartTime = 0
            retractGuardUntil = 0
            didDriveSmoothRetract = false
        }

        if !controlIsRefreshing && !isExternalRefreshing && !isPendingProgrammaticTrigger {
            isAwaitingRefreshControlEnd = false
        }
        if isAwaitingRefreshControlEnd {
            wasDragging = isDragging
            return
        }
        let effectiveRefreshing = isExternalRefreshing || isPendingProgrammaticTrigger || controlIsRefreshing
        if effectiveRefreshing != lastReportedRefreshing {
            // 完成收尾阶段期间不因 UIRefreshControl 尚在收起而重入 refreshing。
            if !(effectiveRefreshing && haloView.physics.phase == .completing) {
                update(isRefreshing: effectiveRefreshing)
            }
            if effectiveRefreshing {
                wasDragging = isDragging
                return
            }
        }
        guard !lastReportedRefreshing else {
            wasDragging = isDragging
            return
        }

        // 仅去除系统安全区/导航栏调整，保留 UIRefreshControl 自身拉距。
        let systemTopAdjustment = scrollView.adjustedContentInset.top - scrollView.contentInset.top
        let pullDistance = max(0, -scrollView.contentOffset.y - systemTopAdjustment)

        if pullDistance <= 4.0 && !isDragging {
            didProgrammaticallyTrigger = false
        }

        // 关键同步：若光环已跨过 72pt 触发阈值处于 armed 态，用户松手瞬间若原生 UIRefreshControl
        // 因系统阈值更高（约 115–130pt）尚未自动触发，则主动同步调用 beginRefreshing() + .valueChanged，
        // 并在下一帧确保 ScrollView 保持在悬停槽位，确保“光环点亮并松手 = 100% 必定触发真实刷新与悬停”。
        if wasDragging && !isDragging && haloView.physics.phase == .armed && !control.isRefreshing && !didProgrammaticallyTrigger {
            didProgrammaticallyTrigger = true
            isPendingProgrammaticTrigger = true
            wasDragging = false
            // 在 beginRefreshing() 之前记录当前静息顶部 inset（完整包含 .large 大标题与 .searchable 抽屉高度），
            // 避免大标题/搜索框页面因错用 safeAreaInsets.top 而将列表向上滚回隐藏光环。
            let restingTopInset = scrollView.adjustedContentInset.top
            let targetOffsetY = -(restingTopInset + max(control.bounds.height, 60))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            update(isRefreshing: true)
            CATransaction.commit()
            DispatchQueue.main.async { [weak self, weak scrollView, weak control] in
                guard let self else { return }
                self.isPendingProgrammaticTrigger = false
                guard let scrollView, let control, !scrollView.isDragging else {
                    self.update(isRefreshing: false)
                    return
                }
                if !control.isRefreshing {
                    control.beginRefreshing()
                    control.sendActions(for: .valueChanged)
                }
                if control.isRefreshing {
                    if scrollView.contentOffset.y > targetOffsetY + 2 {
                        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetOffsetY), animated: true)
                    }
                } else {
                    self.update(isRefreshing: false)
                }
            }
            return
        }
        wasDragging = isDragging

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
