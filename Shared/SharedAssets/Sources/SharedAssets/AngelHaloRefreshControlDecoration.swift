#if os(iOS)
import UIKit

/// 纯 UIKit 120Hz 驱动的原生 `UIRefreshControl` 装饰器（Angel Halo v5）：
/// - 维护不含 `UIRefreshControl` 60pt 悬停增量的连续 `baselineTopInset`，跨 `beginRefreshing()` 零 60pt 跳变；
/// - 关闭隐式动画显式追踪 `centerYConstraint.constant`，与信息流同频移动（0..60pt 居中、>60pt 橡皮筋跟随）；
/// - 只要手指仍在拖拽（`isDragging == true`），即使系统提前置 `control.isRefreshing = true` 也严禁抢跑开转；
/// - 松手先进入 `.settling` 跟随原生弹簧回弹落位至 60pt 槽位，再平滑加速起转；
/// - loading 与 completing 全程追踪 `exposedSlot`：支持上滑淡出、滚离暂停、滑回无缝复现、过拉微加速与尾韵随收；
/// - 分级 `zPosition`（仅首页亮图 Banner 置高，其余页面保持默认不压盖卡片/分组头/大标题）；
/// - 守护 `.large + .searchable` 收起零过冲，并在检测到用户拖拽/主动上滑惯性时立即释放顶锚钳制。
@MainActor
public final class AngelHaloRefreshControlDecoration: NSObject {
    private weak var refreshControl: UIRefreshControl?
    private weak var scrollView: UIScrollView?
    private var scrollViewID: ObjectIdentifier?
    private var originalTint: UIColor?
    private var originalZPosition: CGFloat?

    private var offsetObservation: NSKeyValueObservation?
    private var insetObservation: NSKeyValueObservation?
    private var controlBoundsObservation: NSKeyValueObservation?
    private var controlCenterObservation: NSKeyValueObservation?
    private var constraints: [NSLayoutConstraint] = []
    private var centerYConstraint: NSLayoutConstraint?

    /// 连续基准 inset 的非刷新附加量（`adjustedContentInset.top - safeAreaInsets.top`），
    /// 以及进入刷新前快照的顶部 inset 与 UIRefreshControl 实际新增的刷新 inset（兼容 iOS 26/27 `.large` 大标题把 60pt 同时计入 `safeAreaInsets.top` 的行为）。
    private var nonRefreshingExtraInset: CGFloat = 0
    private var lastNonRefreshingTopInset: CGFloat = 0
    private var appliedRefreshInset: CGFloat = 0
    private var lastContentTravel: CGFloat = 0
    private var lastExposedSlot: CGFloat = 0
    private var lastContentOffsetY: CGFloat = 0
    private var lastMetricsTimestamp: CFTimeInterval = 0

    private var lastReportedRefreshing = false
    private var isExternalRefreshing = false
    private var hasActiveRefreshSession = false
    private var pullGesture = AngelHaloPullGesture()
    private var wasDragging = false
    private var registeredActiveDrag = false
    private var didProgrammaticallyTrigger = false
    private var isPendingProgrammaticTrigger = false
    /// 已显式触发完成/失败收尾，在 `UIRefreshControl` 真正退出 `isRefreshing` 前禁止重入 `.refreshing`。
    private var isAwaitingRefreshControlEnd = false
    private var lastControlRefreshing = false

    /// iOS 26/27 SwiftUI `List`（`.large` 大标题 + `.searchable`）收起零过冲保护状态。
    private var retractTopAnchorY: CGFloat?
    private var retractStartOffsetY: CGFloat?
    private var retractStartTime: CFTimeInterval = 0
    private var retractGuardUntil: CFTimeInterval = 0
    private var didDriveSmoothRetract = false
    private var isClampingRetractOvershoot = false

    public let haloView = AngelHaloRefreshView()

    private var nativeRetraction = AngelHaloNativeRetraction()
    /// 全幅集合视图由系统收起槽位，仅限位。其他列表保留原有回弹策略。
    public var usesNativeRetraction = false

    /// 供 `AngelHaloRefreshPacing.run(scrollViewIDProvider:)` 按滚动视图隔离手势与落位计时。
    public var pacingScrollViewID: ObjectIdentifier? {
        scrollViewID
    }

    public var themeAccentProvider: (() -> AngelHaloColorRGBA?)? {
        didSet { haloView.themeAccentProvider = themeAccentProvider }
    }

    public var overBrightContent: Bool = false {
        didSet {
            haloView.overBrightContent = overBrightContent
            if let control = refreshControl {
                applyZPosition(to: control)
            }
            if let scrollView, let control = refreshControl {
                let baselineTop = currentBaselineTopInset(for: scrollView, controlIsRefreshing: control.isRefreshing)
                let travel = -(scrollView.contentOffset.y + baselineTop)
                updateHaloCenterPosition(in: scrollView, control: control, travel: travel, baselineTop: baselineTop)
            }
        }
    }

    /// 离屏标记（例如 `RoomListViewController` 切走分类页）：离屏时静音触感、暂停 DisplayLink 并通知协调器。
    public var isActiveOnScreen: Bool = true {
        didSet {
            guard oldValue != isActiveOnScreen else { return }
            haloView.isActiveOnScreen = isActiveOnScreen
            if !isActiveOnScreen {
                nativeRetraction = .init()
                pullGesture = .init()
                setRegisteredActiveDrag(false)
                wasDragging = false
                if haloView.physics.phase == .pulling || haloView.physics.phase == .armed {
                    haloView.reset()
                }
            }
            if let svID = scrollViewID {
                AngelHaloDragCoordinator.shared.updateExposure(
                    for: svID,
                    exposedSlot: Double(lastExposedSlot),
                    isActiveOnScreen: isActiveOnScreen
                )
            }
        }
    }

    public var hasNewlyLiveProvider: (() -> Bool)?

    public override init() {
        super.init()
        haloView.onHoverStarted = { [weak self] in
            guard let self, let svID = self.scrollViewID else { return }
            AngelHaloDragCoordinator.shared.markHoverStarted(for: svID)
        }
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
            let svID = ObjectIdentifier(scrollView)
            scrollViewID = svID
            originalTint = control.tintColor
            originalZPosition = control.layer.zPosition
            control.tintColor = .clear
            control.clipsToBounds = false
            control.layer.masksToBounds = false
            applyZPosition(to: control)

            if control.isRefreshing {
                let estimatedRefreshHeight = max(control.bounds.height, CGFloat(AngelHaloPhysicsState.restingSlotHeight))
                appliedRefreshInset = estimatedRefreshHeight
                lastNonRefreshingTopInset = max(0, scrollView.adjustedContentInset.top - estimatedRefreshHeight)
                nonRefreshingExtraInset = max(0, (scrollView.adjustedContentInset.top - scrollView.safeAreaInsets.top) - estimatedRefreshHeight)
            } else {
                appliedRefreshInset = 0
                lastNonRefreshingTopInset = scrollView.adjustedContentInset.top
                nonRefreshingExtraInset = scrollView.adjustedContentInset.top - scrollView.safeAreaInsets.top
            }
            lastControlRefreshing = control.isRefreshing
            lastContentOffsetY = scrollView.contentOffset.y

            haloView.translatesAutoresizingMaskIntoConstraints = false
            haloView.clipsToBounds = false
            haloView.layer.masksToBounds = false
            haloView.themeAccentProvider = themeAccentProvider
            haloView.overBrightContent = overBrightContent
            haloView.isActiveOnScreen = isActiveOnScreen
            control.addSubview(haloView)
            let centerY = haloView.centerYAnchor.constraint(equalTo: control.centerYAnchor, constant: 0)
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
            controlBoundsObservation = control.observe(\.bounds, options: [.new]) { [weak self] ctrl, _ in
                MainActor.assumeIsolated {
                    guard let self, self.haloView.physics.phase != .idle else { return }
                    self.hideSystemSpinnerSubviews(in: ctrl)
                    self.refreshHaloPositionFromCurrentScroll()
                }
            }
            controlCenterObservation = control.observe(\.center, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.refreshHaloPositionFromCurrentScroll()
                }
            }
        }

        update(isRefreshing: isRefreshing)
    }

    /// 同步外部刷新态（如 `.refreshable` 或 `UIRefreshControl` 开始/结束刷新）。
    public func update(isRefreshing: Bool, hasNewlyLiveRooms: Bool? = nil) {
        if isRefreshing { nativeRetraction = .init() }
        isExternalRefreshing = isRefreshing
        let controlRefreshing = refreshControl?.isRefreshing == true
        if !isRefreshing && !controlRefreshing && !isPendingProgrammaticTrigger {
            isAwaitingRefreshControlEnd = false
        }
        if isAwaitingRefreshControlEnd && !isRefreshing {
            return
        }
        if haloView.physics.phase == .completing && !isRefreshing {
            return
        }

        let effectiveRefreshing = isRefreshing || isPendingProgrammaticTrigger || controlRefreshing
        if effectiveRefreshing {
            if !hasActiveRefreshSession {
                hasActiveRefreshSession = true
                if let svID = scrollViewID {
                    AngelHaloDragCoordinator.shared.beginRefreshSession(for: svID)
                }
            }
            // 防未松手偷跑：只要手指仍在拖拽，视觉严格维持 `.armed`，绝不提前进入 `.settling`/`.refreshing`。
            let currentlyDragging = isScrollViewDragging()
            if currentlyDragging {
                return
            }
            if !lastReportedRefreshing {
                lastReportedRefreshing = true
                isAwaitingRefreshControlEnd = false
                transitionIntoSettlingOrRefreshing()
            }
        } else if !effectiveRefreshing && (lastReportedRefreshing || hasActiveRefreshSession) {
            lastReportedRefreshing = false
            hasActiveRefreshSession = false
            if haloView.physics.phase != .completing && haloView.physics.phase != .idle {
                let newlyLive = hasNewlyLiveRooms ?? hasNewlyLiveProvider?() ?? false
                let isSilent = !isActiveOnScreen || Double(lastExposedSlot) < AngelHaloPhysicsState.silentCompletionSlotThreshold
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                haloView.endRefreshing(outcome: .success, hasNewlyLiveRooms: newlyLive, silent: isSilent)
                CATransaction.commit()
            }
        }
    }

    /// 显式通知刷新完成（支持 `.success`「无缝旋星 + 尾韵随收」与 `.failure` 诚实克制淡出）。
    public func notifyRefreshFinished(
        outcome: AngelHaloRefreshOutcome = .success,
        hasNewlyLiveRooms: Bool = false
    ) {
        isExternalRefreshing = false
        isAwaitingRefreshControlEnd = true
        hasActiveRefreshSession = false

        let isSilent = !isActiveOnScreen || Double(lastExposedSlot) < AngelHaloPhysicsState.silentCompletionSlotThreshold
        if lastReportedRefreshing
            || haloView.physics.phase == .refreshing
            || haloView.physics.phase == .settling
            || haloView.physics.phase == .armed {
            lastReportedRefreshing = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haloView.endRefreshing(
                outcome: outcome,
                hasNewlyLiveRooms: outcome == .success ? hasNewlyLiveRooms : false,
                silent: isSilent
            )
            CATransaction.commit()
        }
    }

    /// 在调用 endRefreshing() 的同一主线程事务中，先保存不含刷新槽的静止顶位。
    public func prepareForNativeRetraction() {
        guard usesNativeRetraction, isActiveOnScreen, let scrollView, refreshControl?.isRefreshing == true else { return }
        nativeRetraction.begin(
            restingTopInset: lastNonRefreshingTopInset, adjustedTopInset: scrollView.adjustedContentInset.top,
            offsetY: scrollView.contentOffset.y, size: scrollView.bounds.size,
            isInteracting: scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating,
            now: CACurrentMediaTime()
        )
    }

    /// 取消当前手势和反馈，保留绑定，避免切换分段后重装观察器。
    public func cancelRefresh() {
        isPendingProgrammaticTrigger = false
        didProgrammaticallyTrigger = false
        isExternalRefreshing = false
        hasActiveRefreshSession = false
        lastReportedRefreshing = false
        isAwaitingRefreshControlEnd = refreshControl?.isRefreshing == true
        pullGesture = .init()
        wasDragging = false
        setRegisteredActiveDrag(false)
        nativeRetraction = .init()
        clearRetractGuard()
        haloView.reset()
    }

    public func detach() {
        offsetObservation = nil
        insetObservation = nil
        controlBoundsObservation = nil
        controlCenterObservation = nil
        if let scrollView {
            scrollView.panGestureRecognizer.removeTarget(self, action: #selector(handlePanGesture(_:)))
        }
        setRegisteredActiveDrag(false)
        if let svID = scrollViewID {
            AngelHaloDragCoordinator.shared.unregister(scrollViewID: svID)
        }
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
        scrollViewID = nil
        originalTint = nil
        originalZPosition = nil
        nonRefreshingExtraInset = 0
        lastNonRefreshingTopInset = 0
        appliedRefreshInset = 0
        lastContentTravel = 0
        lastExposedSlot = 0
        lastContentOffsetY = 0
        lastMetricsTimestamp = 0
        lastReportedRefreshing = false
        lastControlRefreshing = false
        isExternalRefreshing = false
        hasActiveRefreshSession = false
        wasDragging = false
        pullGesture = .init()
        didProgrammaticallyTrigger = false
        isPendingProgrammaticTrigger = false
        isAwaitingRefreshControlEnd = false
        nativeRetraction = .init()
        clearRetractGuard()
    }

    // MARK: - Private 120Hz Sync

    private func applyZPosition(to control: UIRefreshControl) {
        if overBrightContent {
            if control.layer.zPosition < 1000 {
                control.layer.zPosition = 1000
            }
        } else {
            let target = originalZPosition ?? 0
            if control.layer.zPosition != target {
                control.layer.zPosition = target
            }
        }
    }

    private func isScrollViewDragging(explicitPanState: UIGestureRecognizer.State? = nil) -> Bool {
        guard let scrollView else { return false }
        let panState = explicitPanState ?? scrollView.panGestureRecognizer.state
        let isPanEnded = panState == .ended || panState == .cancelled || panState == .failed
        return isActiveOnScreen && scrollView.isTracking && !scrollView.isDecelerating && !isPanEnded
            && (panState == .began || panState == .changed)
    }

    private func setRegisteredActiveDrag(_ active: Bool) {
        guard registeredActiveDrag != active else { return }
        registeredActiveDrag = active
        guard let svID = scrollViewID else { return }
        if active {
            AngelHaloDragCoordinator.shared.beginDrag(for: svID)
        } else {
            AngelHaloDragCoordinator.shared.endDrag(for: svID)
        }
    }

    private func clearRetractGuard() {
        retractTopAnchorY = nil
        retractStartOffsetY = nil
        retractStartTime = 0
        retractGuardUntil = 0
        didDriveSmoothRetract = false
    }

    private func currentBaselineTopInset(for scrollView: UIScrollView, controlIsRefreshing: Bool) -> CGFloat {
        CGFloat(AngelHaloPhysicsState.baselineTopInset(
            adjustedTopInset: Double(scrollView.adjustedContentInset.top),
            safeAreaTop: Double(scrollView.safeAreaInsets.top),
            isControlRefreshing: controlIsRefreshing,
            nonRefreshingExtraInset: Double(nonRefreshingExtraInset),
            appliedRefreshInset: Double(appliedRefreshInset)
        ))
    }

    private func transitionIntoSettlingOrRefreshing(verticalVelocity: CGFloat = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if haloView.physics.phase == .armed || haloView.physics.phase == .pulling {
            if let svID = scrollViewID {
                AngelHaloDragCoordinator.shared.markSettling(for: svID)
            }
            haloView.beginSettling(travel: lastExposedSlot, verticalVelocity: verticalVelocity)
        } else if haloView.physics.phase != .refreshing && haloView.physics.phase != .settling {
            haloView.beginRefreshing()
        }
        CATransaction.commit()
    }

    private func refreshHaloPositionFromCurrentScroll() {
        guard haloView.physics.phase != .idle, let scrollView, let control = refreshControl else { return }
        let baselineTop = currentBaselineTopInset(for: scrollView, controlIsRefreshing: control.isRefreshing)
        let travel = -(scrollView.contentOffset.y + baselineTop)
        updateHaloCenterPosition(in: scrollView, control: control, travel: travel, baselineTop: baselineTop)
    }

    private func updateHaloCenterPosition(
        in scrollView: UIScrollView,
        control: UIRefreshControl,
        travel: CGFloat,
        baselineTop: CGFloat
    ) {
        let clampedTravel = max(0, travel)
        let windowSafeTop = scrollView.window?.safeAreaInsets.top ?? max(0, baselineTop - 44.0)
        let slotTopInScrollView: CGFloat
        let maxOverpullOffset: Double?

        if overBrightContent {
            // 首页有 Hero Banner：槽位起点锚定在灵动岛/状态栏正下方（安全区护眼渐暗区顶边），
            // 下拉 0..60pt 居中随流滑出，过拉限幅 28pt 绝不落入 Hero 标题区。
            let anchorTop = min(baselineTop, windowSafeTop)
            slotTopInScrollView = scrollView.contentOffset.y + anchorTop
            maxOverpullOffset = 28.0
        } else {
            // 全站非 Hero 页统一公式：
            // - `.large` 大标题（+ `.searchable`）页拉伸时大标题与搜索框随内容下移，空白槽位开在紧凑导航栏底边（windowSafeTop + 44）与大标题之间；
            // - `.inline` 页 `baselineTop == windowSafeTop + 44`，自然落于导航栏正下方；
            // - `RoomListViewController` `baselineTop == 0`，自然落于双层分类栏正下方。
            let compactBarBottom = windowSafeTop + 44.0
            // `.large` 大标题页在紧凑工具栏（compactBarBottom）与大标题之间自带约 14pt 呼吸间距，
            // 槽位起点取 compactBarBottom + 6 使微星启明与 60pt 悬停居中于上下留白对称中心（绝不贴近工具栏或大标题）。
            let isLargeTitleLayout = baselineTop > compactBarBottom + 20.0
            let effectiveTop = isLargeTitleLayout ? (compactBarBottom + 6.0) : min(baselineTop, compactBarBottom)
            slotTopInScrollView = scrollView.contentOffset.y + effectiveTop
            maxOverpullOffset = nil
        }

        let offsetFromTop = CGFloat(AngelHaloPhysicsState.slotCenterOffsetFromTop(
            travel: Double(clampedTravel),
            maxOverpullOffset: maxOverpullOffset
        ))
        var targetCenterYInScrollView = slotTopInScrollView + offsetFromTop

        // 防止 RoomListViewController（clipsToBounds == true 且 baselineTop == 0）在初拉或回弹上滑时
        // 越过 collectionView.bounds.minY 被顶部硬腰斩裁切。
        if scrollView.clipsToBounds && !overBrightContent {
            let minSafeCenterY = scrollView.bounds.minY + 16.0
            if targetCenterYInScrollView < minSafeCenterY {
                targetCenterYInScrollView = minSafeCenterY
            }
        }

        let targetInControl = control.convert(
            CGPoint(x: scrollView.bounds.midX, y: targetCenterYInScrollView),
            from: scrollView
        )
        let desiredConstant = targetInControl.y - control.bounds.midY
        if abs((centerYConstraint?.constant ?? 0) - desiredConstant) > 0.1 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            centerYConstraint?.constant = desiredConstant
            CATransaction.commit()
        }
    }

    @objc private func handlePanGesture(_ gesture: UIPanGestureRecognizer) {
        guard let scrollView else { return }
        if gesture.state == .began { pullGesture = .init() }
        syncPullMetrics(from: scrollView, explicitPanState: gesture.state)
    }

    private func syncPullMetrics(
        from scrollView: UIScrollView,
        explicitPanState: UIGestureRecognizer.State? = nil
    ) {
        guard let control = refreshControl else { return }
        let panState = explicitPanState ?? scrollView.panGestureRecognizer.state
        let isDragging = isScrollViewDragging(explicitPanState: explicitPanState)
        setRegisteredActiveDrag(isDragging)

        // 即使光环已消失，系统仍可能继续回收槽位。沿用本帧的原生动画，只截断越界部分。
        if nativeRetraction.isActive, !isClampingRetractOvershoot,
           let target = nativeRetraction.correction(
               offsetY: scrollView.contentOffset.y, size: scrollView.bounds.size,
               isInteracting: scrollView.isTracking || scrollView.isDragging || panState == .began,
               now: CACurrentMediaTime()
           ) {
            isClampingRetractOvershoot = true
            scrollView.contentOffset.y = target
            isClampingRetractOvershoot = false
            return
        }

        let controlIsRefreshing = control.isRefreshing
        if !controlIsRefreshing && !isPendingProgrammaticTrigger {
            nonRefreshingExtraInset = scrollView.adjustedContentInset.top - scrollView.safeAreaInsets.top
            lastNonRefreshingTopInset = scrollView.adjustedContentInset.top
            appliedRefreshInset = 0
        } else if controlIsRefreshing {
            // iOS 26/27 `.large + .searchable` 页面中 UIRefreshControl 的 60pt 刷新 inset 可能分多帧
            // 渐进增长至 60pt；持续取单调递增最大值（上限 60pt），保证每一帧 baselineTop 严丝合缝，
            // 且后续上滑折叠导航栏时保持锁定 60pt 同步追踪导航栏高度变化。
            let insetDelta = scrollView.adjustedContentInset.top - lastNonRefreshingTopInset
            let maxRefreshInset = CGFloat(AngelHaloPhysicsState.restingSlotHeight)
            if insetDelta > appliedRefreshInset {
                appliedRefreshInset = min(insetDelta, maxRefreshInset)
            }
        }

        let baselineTop = currentBaselineTopInset(for: scrollView, controlIsRefreshing: controlIsRefreshing)
        let contentTravel = -(scrollView.contentOffset.y + baselineTop)
        let exposedSlot = max(0, contentTravel)
        let phase = haloView.physics.phase
        let trackingPull = isDragging && (phase == .idle || phase == .pulling || phase == .armed)
        let pullDistance = pullGesture.distance(
            tracking: trackingPull,
            translation: trackingPull ? scrollView.panGestureRecognizer.translation(in: scrollView.window).y : 0,
            exposure: exposedSlot, topInset: baselineTop, size: scrollView.bounds.size
        )

        // 普通滚动只记录刷新前的基准。跳过子视图遍历、坐标转换、约束与渲染工作。
        if phase == .idle, pullDistance <= AngelHaloPhysicsState.deadzone,
           !controlIsRefreshing, !lastControlRefreshing, !isExternalRefreshing, !isPendingProgrammaticTrigger,
           !lastReportedRefreshing, !hasActiveRefreshSession, !isAwaitingRefreshControlEnd,
           retractTopAnchorY == nil {
            wasDragging = false
            if exposedSlot <= 4 { didProgrammaticallyTrigger = false }
            lastMetricsTimestamp = 0
            lastContentTravel = 0
            lastContentOffsetY = scrollView.contentOffset.y
            return
        }
        applyZPosition(to: control)
        if control.clipsToBounds {
            control.clipsToBounds = false
            control.layer.masksToBounds = false
        }
        hideSystemSpinnerSubviews(in: control)
        let now = CACurrentMediaTime()
        let dt: CFTimeInterval = lastMetricsTimestamp == 0
            ? (1.0 / 60.0)
            : min(max(now - lastMetricsTimestamp, 0.002), 0.1)
        let verticalVelocity = (contentTravel - lastContentTravel) / CGFloat(dt)
        let contentOffsetDeltaY = scrollView.contentOffset.y - lastContentOffsetY
        lastMetricsTimestamp = now
        lastContentTravel = contentTravel
        lastExposedSlot = exposedSlot
        lastContentOffsetY = scrollView.contentOffset.y

        if let svID = scrollViewID {
            AngelHaloDragCoordinator.shared.updateExposure(
                for: svID,
                exposedSlot: Double(exposedSlot),
                isActiveOnScreen: isActiveOnScreen
            )
        }

        // 显式更新光环中心位置（无隐式动画），全周期与信息流同频移动。
        updateHaloCenterPosition(
            in: scrollView,
            control: control,
            travel: contentTravel,
            baselineTop: baselineTop
        )

        // MARK: Retract Overshoot Guard（收起零过冲 + 主动上滑立即放行）
        let controlJustEnded = lastControlRefreshing && !controlIsRefreshing
        lastControlRefreshing = controlIsRefreshing

        let panVelocityY = Double(scrollView.panGestureRecognizer.velocity(in: scrollView).y)
        let shouldReleaseGuard = AngelHaloPhysicsState.shouldReleaseRetractGuard(
            isDragging: isDragging,
            isDecelerating: scrollView.isDecelerating,
            panVelocityY: panVelocityY,
            contentOffsetDeltaY: Double(contentOffsetDeltaY),
            usesNativeRetraction: usesNativeRetraction
        )

        if shouldReleaseGuard {
            clearRetractGuard()
        } else if controlJustEnded {
            // 仅在顶部静息附近（exposedSlot >= 14pt）结束刷新时启用顶锚保护；
            // 若用户已滚离顶部，绝不设置 retractTopAnchorY，保持阅读位置纹丝不动。
            let restingOffsetY = -scrollView.adjustedContentInset.top
            if scrollView.contentOffset.y <= restingOffsetY + 2.0
                && Double(exposedSlot) >= AngelHaloPhysicsState.silentCompletionSlotThreshold {
                retractTopAnchorY = restingOffsetY
                retractStartOffsetY = scrollView.contentOffset.y
                retractStartTime = now
                retractGuardUntil = now + AngelHaloPhysicsState.retractionWindow
                didDriveSmoothRetract = false
            }
        }

        if !shouldReleaseGuard,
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
                    withDuration: 0.32,
                    delay: 0,
                    usingSpringWithDamping: 1.0,
                    initialSpringVelocity: 0,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) { [weak scrollView] in
                    guard let scrollView, !scrollView.isDragging, !scrollView.isDecelerating else { return }
                    scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: anchorY)
                }
            } else if currentY > anchorY + 0.25 {
                isClampingRetractOvershoot = true
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: anchorY), animated: false)
                isClampingRetractOvershoot = false
            }
        } else if now >= retractGuardUntil {
            clearRetractGuard()
        }

        // MARK: Refresh / Settling / Completing Lifecycle
        if !controlIsRefreshing && !isExternalRefreshing && !isPendingProgrammaticTrigger {
            isAwaitingRefreshControlEnd = false
            hasActiveRefreshSession = false
        }

        if contentTravel <= 4.0 && !isDragging && !controlIsRefreshing && !isPendingProgrammaticTrigger {
            didProgrammaticallyTrigger = false
        }

        // 1. 若正处于 .completing（含 0.48..0.80s 尾韵随收窗口），继续同步 exposedSlot 驱动平滑消散，绝不提前 return。
        if haloView.physics.phase == .completing {
            wasDragging = isDragging
            if usesNativeRetraction, !controlIsRefreshing,
               Double(exposedSlot) <= AngelHaloPhysicsState.pauseDisplayLinkSlotThreshold {
                haloView.reset()
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haloView.updatePull(distance: exposedSlot, isDragging: isDragging)
            CATransaction.commit()
            return
        }

        if isAwaitingRefreshControlEnd {
            wasDragging = isDragging
            return
        }

        let effectiveRefreshing = isExternalRefreshing || isPendingProgrammaticTrigger || controlIsRefreshing

        // 2. 防未松手偷跑：哪怕系统已自动置 control.isRefreshing = true，只要仍在拖拽，视觉保持 .armed 跟手转星！
        if isDragging {
            if effectiveRefreshing && !hasActiveRefreshSession {
                hasActiveRefreshSession = true
                if let svID = scrollViewID {
                    AngelHaloDragCoordinator.shared.beginRefreshSession(for: svID)
                }
            }
            wasDragging = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            haloView.updatePull(distance: trackingPull ? pullDistance : exposedSlot, isDragging: true)
            CATransaction.commit()
            return
        }

        // 3. 松手瞬间（wasDragging && !isDragging）：
        if wasDragging && !isDragging {
            wasDragging = false
            let isCancelled = panState == .cancelled || panState == .failed
            if effectiveRefreshing {
                // 慢拉超过系统阈值后松手：请求已运行，视觉此刻正式从 .armed 切入 .settling 随弹簧落位。
                if !lastReportedRefreshing {
                    lastReportedRefreshing = true
                    transitionIntoSettlingOrRefreshing(verticalVelocity: verticalVelocity)
                } else {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    haloView.updatePull(distance: exposedSlot, isDragging: false)
                    CATransaction.commit()
                }
                return
            } else if haloView.physics.phase == .armed && !didProgrammaticallyTrigger && !isCancelled {
                // 78pt+ 松手（尚未达到 UIKit 原生自动触发阈值）：
                // 1) 在 pan.ended 当帧立刻切入 .settling，确保环绕星零倒转并保持连续前向余韵；
                // 2) 必须在下一 runloop（UIScrollView 完成 pan.ended、scrollView.isDragging 变为 false 后）
                //    调用 control.beginRefreshing() + .valueChanged，否则 UIKit 在 isDragging == true 期间
                //    不会锁定 UIRefreshControl 的 60pt 刷新 inset，导致列表误弹回 0pt；
                // 3) 紧接着调用 setContentOffset(targetOffsetY, animated: true) 覆盖归零回弹目标，
                //    让列表与光环 1:1 平滑回弹落位至 60pt 槽位（零弹回 0pt、零先上冲再下顿）。
                didProgrammaticallyTrigger = true
                isPendingProgrammaticTrigger = true
                hasActiveRefreshSession = true
                lastReportedRefreshing = true
                if let svID = scrollViewID {
                    AngelHaloDragCoordinator.shared.beginRefreshSession(for: svID)
                }
                let restingBaseline = baselineTop
                let slotHeight = max(control.bounds.height, CGFloat(AngelHaloPhysicsState.restingSlotHeight))
                let targetOffsetY = -(restingBaseline + slotHeight)
                transitionIntoSettlingOrRefreshing(verticalVelocity: verticalVelocity)

                DispatchQueue.main.async { [weak self, weak scrollView, weak control] in
                    guard let self, self.isPendingProgrammaticTrigger else { return }
                    self.isPendingProgrammaticTrigger = false
                    guard let scrollView, let control, !scrollView.isDragging else {
                        if let control, !control.isRefreshing {
                            self.update(isRefreshing: false)
                        }
                        return
                    }
                    if !control.isRefreshing {
                        control.beginRefreshing()
                        control.sendActions(for: .valueChanged)
                    }
                    if control.isRefreshing {
                        self.lastControlRefreshing = true
                        let insetDelta = scrollView.adjustedContentInset.top - self.lastNonRefreshingTopInset
                        let maxRefreshInset = CGFloat(AngelHaloPhysicsState.restingSlotHeight)
                        if insetDelta > self.appliedRefreshInset {
                            self.appliedRefreshInset = min(insetDelta, maxRefreshInset)
                        }
                        let liveTargetY = min(targetOffsetY, -scrollView.adjustedContentInset.top)
                        if abs(scrollView.contentOffset.y - liveTargetY) > 1.0 {
                            scrollView.setContentOffset(
                                CGPoint(x: scrollView.contentOffset.x, y: liveTargetY),
                                animated: true
                            )
                        }
                    } else {
                        self.hasActiveRefreshSession = false
                        self.update(isRefreshing: false)
                    }
                }
                return
            }
        }

        // 4. 非拖拽状态同步刷新态：
        if effectiveRefreshing != lastReportedRefreshing {
            update(isRefreshing: effectiveRefreshing)
        }

        // 未达阈值或手势取消时立即收起残留星尘，惯性回弹不得重新点亮。
        if haloView.physics.phase == .pulling || haloView.physics.phase == .armed {
            haloView.reset()
            return
        }
        guard haloView.physics.phase != .idle else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        haloView.updatePull(distance: exposedSlot, isDragging: false)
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
