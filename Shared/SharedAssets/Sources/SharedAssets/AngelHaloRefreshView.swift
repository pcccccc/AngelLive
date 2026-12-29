#if os(iOS)
import UIKit
#if canImport(CoreMotion)
import CoreMotion
#endif

/// 纯 UIKit 120Hz 渲染的「3D Angel Halo v5」自定义下拉刷新视图：
/// - 方案 A「微星织环」0→1 真零渐显、双翼流光织环、3D 倾角展开与过拉张力；
/// - 115pt/圈 1:1 跟手环绕星（自适应速度/方向彗尾、真 3D 前后景深遮挡）；
/// - 收尾 1「无缝旋星 + 尾韵随收」（首帧与 loading 100% 像素连续）与诚实克制失败淡出；
/// - 零文字、零白底圆盘、零毛玻璃底托。
@MainActor
public final class AngelHaloRefreshView: UIView {
    /// 光环本体有效尺寸（48 × 16.4pt 3D 椭圆，画布外扩至 164 × 120pt 完整容纳星尘与光晕不裁切）。
    public static let haloSize = CGSize(width: 48, height: 16.4)
    public static let canvasSize = CGSize(width: 164, height: 120)

    public var themeAccentProvider: (() -> AngelHaloColorRGBA?)?
    public var onHoverStarted: (() -> Void)?

    public var overBrightContent: Bool = false {
        didSet {
            physics.overBrightContent = overBrightContent
            guard oldValue != overBrightContent else { return }
            if !isHidden { setNeedsDisplay() }
        }
    }

    /// 离屏控制（例如 JXSegmentedView 切走分类页）：离屏时静音触感并暂停 DisplayLink 与陀螺仪。
    public var isActiveOnScreen: Bool = true {
        didSet {
            guard oldValue != isActiveOnScreen else { return }
            if !isActiveOnScreen {
                stopDisplayLink()
                stopGyroIfNeeded()
            } else {
                reconcileDisplayLink()
                updateGyroLifecycle()
                if !isHidden { setNeedsDisplay() }
            }
        }
    }

    public private(set) var physics = AngelHaloPhysicsState()

    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
    private var lastPullTimestamp: CFTimeInterval = 0
    private var reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled
    private var softHaptic = UIImpactFeedbackGenerator(style: .soft)
    private var rigidHaptic = UIImpactFeedbackGenerator(style: .rigid)
    private var particles: [StardustParticle] = []
    private var stardustSpawnAccumulator: Double = 0
    private var particleSeed: UInt64 = 0xA46E_1A10

    #if canImport(CoreMotion)
    private var motionManager: CMMotionManager?
    private var isGyroRunning = false
    #endif

    private struct StardustParticle {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var age: Double
        var lifetime: Double
        var radius: CGFloat
        var isEmerald: Bool
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        layer.masksToBounds = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        contentMode = .redraw
        isHidden = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceMotionChange),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActive),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: AngelHaloRefreshView, _) in
            if !self.isHidden { self.setNeedsDisplay() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        stopDisplayLink()
        stopGyroIfNeeded()
    }

    public override var intrinsicContentSize: CGSize {
        Self.canvasSize
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopDisplayLink()
            stopGyroIfNeeded()
        } else {
            reduceMotion = UIAccessibility.isReduceMotionEnabled
            reconcileDisplayLink()
            updateGyroLifecycle()
            if !isHidden { setNeedsDisplay() }
        }
    }

    // MARK: - Public Driving API (120Hz Synchronous)

    public func updatePull(distance: CGFloat, isDragging: Bool) {
        if physics.phase == .idle, !isDragging || distance <= AngelHaloPhysicsState.deadzone { return }
        let now = CACurrentMediaTime()
        let dt: Double
        if lastPullTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = min(max(now - lastPullTimestamp, 0.002), 0.1)
        }
        lastPullTimestamp = now

        let previousPhase = physics.phase
        let haptics = physics.updatePull(
            distance: Double(distance),
            isDragging: isDragging,
            dt: dt,
            reduceMotion: reduceMotion
        )
        if previousPhase == .idle && physics.phase != .idle && isActiveOnScreen {
            softHaptic.prepare()
            rigidHaptic.prepare()
        }
        fire(haptics)
        if haptics.contains(.igniteThreshold) && !reduceMotion {
            spawnIgnitionBurst(count: 10, emeraldCount: 0)
        }
        if previousPhase != .refreshing && physics.phase == .refreshing {
            onHoverStarted?()
        }
        reconcileDisplayLink()
        updateGyroLifecycle()
        if !isHidden { setNeedsDisplay() }
    }

    public func beginSettling(travel: CGFloat, verticalVelocity: CGFloat = 0) {
        let previousPhase = physics.phase
        physics.beginSettling(
            travel: Double(travel),
            verticalVelocity: Double(verticalVelocity),
            reduceMotion: reduceMotion
        )
        if previousPhase != .refreshing && physics.phase == .refreshing {
            onHoverStarted?()
        }
        reconcileDisplayLink()
        updateGyroLifecycle()
        if !isHidden { setNeedsDisplay() }
    }

    public func beginRefreshing() {
        let previousPhase = physics.phase
        let wasArmedOrSettling = previousPhase == .armed || previousPhase == .settling
        physics.beginRefreshing(reduceMotion: reduceMotion)
        if !wasArmedOrSettling && !reduceMotion {
            spawnIgnitionBurst(count: 10, emeraldCount: 0)
        }
        if previousPhase != .refreshing && physics.phase == .refreshing {
            onHoverStarted?()
        }
        reconcileDisplayLink()
        updateGyroLifecycle()
        if !isHidden { setNeedsDisplay() }
    }

    public func endRefreshing(
        outcome: AngelHaloRefreshOutcome = .success,
        hasNewlyLiveRooms: Bool = false,
        silent: Bool = false
    ) {
        stopGyroIfNeeded()
        let effectiveSilent = silent || !isActiveOnScreen
        let haptics = physics.endRefreshing(
            outcome: outcome,
            hasNewlyLiveRooms: hasNewlyLiveRooms,
            silent: effectiveSilent,
            reduceMotion: reduceMotion
        )
        if effectiveSilent || outcome == .failure {
            particles.removeAll()
        }
        fire(haptics)
        reconcileDisplayLink()
        if !isHidden { setNeedsDisplay() }
    }

    public func reset() {
        stopGyroIfNeeded()
        particles.removeAll()
        lastPullTimestamp = 0
        physics.resetToIdle()
        isHidden = true
        stopDisplayLink()
    }

    // MARK: - Notifications

    @objc private func handleReduceMotionChange() {
        reduceMotion = UIAccessibility.isReduceMotionEnabled
        if reduceMotion {
            stopGyroIfNeeded()
            particles.removeAll()
        }
        reconcileDisplayLink()
        if !isHidden { setNeedsDisplay() }
    }

    @objc private func handleAppWillResignActive() {
        stopGyroIfNeeded()
        stopDisplayLink()
    }

    // MARK: - Haptics

    private func fire(_ events: [AngelHaloHapticEvent]) {
        guard isActiveOnScreen, window != nil else { return }
        for event in events {
            switch event {
            case .flipThreshold:
                softHaptic.impactOccurred(intensity: event.intensity)
                rigidHaptic.prepare()
            case .igniteThreshold:
                rigidHaptic.impactOccurred(intensity: event.intensity)
            case .complete:
                softHaptic.impactOccurred(intensity: event.intensity)
            }
        }
    }

    // MARK: - 120Hz CADisplayLink

    private func reconcileDisplayLink() {
        if physics.phase == .idle {
            isHidden = true
            particles.removeAll(keepingCapacity: true)
            stardustSpawnAccumulator = 0
            stopDisplayLink()
            return
        }
        isHidden = false
        guard window != nil, isActiveOnScreen else {
            stopDisplayLink()
            return
        }
        if physics.isScrolledAwayDuringRefresh {
            // 滚离顶部（exposedSlot <= 4pt）自动暂停 120Hz DisplayLink 省电，保留逻辑刷新态。
            stopDisplayLink()
            return
        }
        let needsLink = physics.needsActiveDisplayLink || !particles.isEmpty
        if needsLink {
            startDisplayLinkIfNeeded()
        } else {
            stopDisplayLink()
        }
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        lastDisplayTimestamp = 0
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastDisplayTimestamp = 0
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt: Double
        if lastDisplayTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = min(max(now - lastDisplayTimestamp, 0.001), 0.05)
        }
        lastDisplayTimestamp = now

        let previousPhase = physics.phase
        physics.advance(dt: dt, reduceMotion: reduceMotion)
        if previousPhase != .refreshing && physics.phase == .refreshing {
            onHoverStarted?()
        }
        if physics.phase == .idle {
            reconcileDisplayLink()
            return
        }
        updateGyroLifecycle()
        stepParticles(dt: dt)

        if physics.isScrolledAwayDuringRefresh || (!physics.needsActiveDisplayLink && particles.isEmpty) {
            stopDisplayLink()
        }
        if !isHidden { setNeedsDisplay() }
    }

    // MARK: - CoreMotion 30Hz Gyro Easter Egg

    private func updateGyroLifecycle() {
        if physics.shouldEnableGyro(reduceMotion: reduceMotion), window != nil, isActiveOnScreen {
            startGyroIfNeeded()
        } else {
            stopGyroIfNeeded()
        }
    }

    private func startGyroIfNeeded() {
        #if canImport(CoreMotion)
        guard !isGyroRunning else { return }
        let manager = motionManager ?? CMMotionManager()
        guard manager.isDeviceMotionAvailable else { return }
        motionManager = manager
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        isGyroRunning = true
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            MainActor.assumeIsolated {
                let normalized = min(max(motion.gravity.x / 0.45, -1.0), 1.0)
                self.physics.updateGyroTilt(normalizedRoll: normalized, reduceMotion: self.reduceMotion)
            }
        }
        #endif
    }

    private func stopGyroIfNeeded() {
        #if canImport(CoreMotion)
        guard isGyroRunning else { return }
        motionManager?.stopDeviceMotionUpdates()
        isGyroRunning = false
        #endif
    }

    // MARK: - Vertical Stardust Particles

    private func nextUnitRandom() -> Double {
        particleSeed = particleSeed &* 6364136223846793005 &+ 1442695040888963407
        return Double((particleSeed >> 33) & 0xFFFF_FFFF) / Double(0xFFFF_FFFF)
    }

    private func spawnIgnitionBurst(count: Int, emeraldCount: Int) {
        let halfW = Self.haloSize.width * 0.52
        for i in 0..<count {
            let spread = (Double(i) / Double(max(1, count - 1))) * 2.0 - 1.0
            let jitter = (nextUnitRandom() - 0.5) * 0.24
            let x = CGFloat((spread + jitter) * Double(halfW))
            let y = CGFloat((nextUnitRandom() - 0.5) * 5.0)
            let vx = CGFloat((nextUnitRandom() - 0.5) * 3.5)
            let vy = CGFloat(-(34.0 + nextUnitRandom() * 28.0))
            let lifetime = 0.55 + nextUnitRandom() * 0.34
            let radius = CGFloat(1.4 + nextUnitRandom() * 1.25)
            particles.append(StardustParticle(
                x: x, y: y, vx: vx, vy: vy,
                age: 0, lifetime: lifetime, radius: radius,
                isEmerald: i < emeraldCount
            ))
        }
    }

    private func stepParticles(dt: Double) {
        let shouldSpawn = (physics.phase == .refreshing && !physics.isScrolledAwayDuringRefresh && physics.slotVisibility() > 0.25)
            || physics.phase == .armed
        if shouldSpawn && !reduceMotion {
            stardustSpawnAccumulator += dt
            let interval = physics.phase == .refreshing ? 0.085 : 0.16
            if stardustSpawnAccumulator >= interval {
                stardustSpawnAccumulator = 0
                if particles.count < 14 {
                    let halfW = Self.haloSize.width * 0.48
                    let x = CGFloat((nextUnitRandom() * 2.0 - 1.0) * Double(halfW))
                    let y = CGFloat((nextUnitRandom() - 0.5) * 4.5)
                    particles.append(StardustParticle(
                        x: x, y: y,
                        vx: CGFloat((nextUnitRandom() - 0.5) * 2.0),
                        vy: CGFloat(-(24.0 + nextUnitRandom() * 20.0)),
                        age: 0,
                        lifetime: 0.80 + nextUnitRandom() * 0.40,
                        radius: CGFloat(1.3 + nextUnitRandom() * 1.15),
                        isEmerald: false
                    ))
                }
            }
        } else {
            stardustSpawnAccumulator = 0
        }

        var index = particles.count - 1
        while index >= 0 {
            particles[index].age += dt
            if particles[index].age >= particles[index].lifetime {
                particles.remove(at: index)
            } else {
                particles[index].x += particles[index].vx * CGFloat(dt)
                particles[index].y += particles[index].vy * CGFloat(dt)
                particles[index].vy *= CGFloat(pow(0.82, dt))
            }
            index -= 1
        }
    }

    // MARK: - CoreGraphics 120Hz Drawing

    public override func draw(_ rect: CGRect) {
        guard physics.phase != .idle, let ctx = UIGraphicsGetCurrentContext() else { return }
        let isDarkMode = traitCollection.userInterfaceStyle == .dark
        let palette = AngelHaloPalette.resolve(
            themeAccent: themeAccentProvider?(),
            isDarkMode: isDarkMode,
            overBrightContent: overBrightContent,
            hasNewlyLiveRooms: physics.hasNewlyLiveRooms
        )

        if physics.phase == .completing {
            switch physics.completionOutcome {
            case .success:
                drawSeamlessSpiralPearlCompletion(in: ctx, palette: palette, isDarkMode: isDarkMode)
            case .failure:
                drawFailureFadeOut(in: ctx, palette: palette, isDarkMode: isDarkMode)
            }
            return
        }

        let snap = physics.pullSnapshot(reduceMotion: reduceMotion)
        let alpha = CGFloat(snap.effectiveAlpha)
        let particleAlpha = CGFloat(max(snap.overallAlpha, 0.25) * snap.slotVisibility)
        guard alpha > 0.004 || (!particles.isEmpty && particleAlpha > 0.01) else { return }

        let center = CGPoint(
            x: bounds.midX,
            y: bounds.midY + CGFloat(physics.hoverOffsetY(reduceMotion: reduceMotion))
        )

        // 0. 首页亮图上的极柔护眼顶幕羽化晕（透明度严格乘以 overallAlpha * slotVisibility，绝不突兀闪现）
        if overBrightContent && alpha > 0.004 {
            drawOverBrightProtectiveVignette(
                in: ctx,
                center: center,
                rx: CGFloat(max(snap.rx, 16.0)),
                alpha: alpha
            )
        }

        // 1. 垂直上升星尘（不受光环 -7° 倾斜影响，呈现垂直重力立体反差）
        if !particles.isEmpty && !reduceMotion && particleAlpha > 0.01 {
            drawParticles(in: ctx, origin: center, palette: palette, globalAlpha: particleAlpha)
        }

        guard alpha > 0.004 else { return }

        let rx = CGFloat(snap.rx)
        let ry = CGFloat(snap.ry)
        let tiltRad = CGFloat(snap.tiltDegrees * .pi / 180.0)
        let tiltMix = CGFloat(snap.tiltMix)

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: tiltRad)

        // 2. 中心柔晕（glowR = (10 + 19*p) * tensionScale，透明度随 overallAlpha * (0.28 + 0.32*tiltMix) 柔缓铺开）
        let glowAlpha = CGFloat(snap.glowAlpha * snap.slotVisibility)
        if glowAlpha > 0.004 {
            drawCenterSoftGlow(
                in: ctx,
                radius: CGFloat(snap.glowRadius),
                palette: palette,
                isDarkMode: isDarkMode,
                alpha: glowAlpha
            )
        }

        // 3. 圣光点燃冲击波（沿 -7° 平面向外扩散）
        if physics.shockwaveProgress > 0 && !reduceMotion {
            drawShockwave(
                in: ctx,
                rx: rx,
                ry: ry,
                palette: palette,
                progress: CGFloat(physics.shockwaveProgress),
                visibility: CGFloat(snap.slotVisibility)
            )
        }

        // 4. 双翼流光织环（p = 0.16..0.62）或完整 3D 天使环（含真 3D 前后景深与环绕星遮挡层次）
        let orbitAppear = CGFloat(snap.orbitStarAppear)
        let orbitAlpha = alpha * orbitAppear
        let headAngle = CGFloat(snap.spinAngle)
        let orbitInBack = sin(headAngle) < 0

        if snap.weaveFraction < 0.999 && !reduceMotion {
            if snap.weaveFraction > 0.002 {
                drawWeavingHaloWings(
                    in: ctx,
                    rx: rx,
                    ry: ry,
                    weaveFrac: CGFloat(snap.weaveFraction),
                    tiltMix: tiltMix,
                    palette: palette,
                    isDarkMode: isDarkMode,
                    alpha: alpha
                )
            }
            if orbitAlpha > 0.01 && !reduceMotion {
                drawOrbitingStarAndComet(
                    in: ctx,
                    rx: rx,
                    ry: ry,
                    headAngle: headAngle,
                    tailSpan: CGFloat(snap.tailArcSpan),
                    tailDirection: CGFloat(snap.tailDirection),
                    palette: palette,
                    isDarkMode: isDarkMode,
                    alpha: orbitAlpha
                )
            }
        } else {
            // 完整 3D 光环：后弧 →（若星在后半弧则先绘星实现真实遮挡）→ 前弧 →（若星在前半弧则绘于最前）
            drawHaloRingBackAndAura(
                in: ctx,
                rx: rx,
                ry: ry,
                tiltMix: tiltMix,
                palette: palette,
                isDarkMode: isDarkMode,
                alpha: alpha
            )
            if orbitAlpha > 0.01 && !reduceMotion && orbitInBack {
                drawOrbitingStarAndComet(
                    in: ctx,
                    rx: rx,
                    ry: ry,
                    headAngle: headAngle,
                    tailSpan: CGFloat(snap.tailArcSpan),
                    tailDirection: CGFloat(snap.tailDirection),
                    palette: palette,
                    isDarkMode: isDarkMode,
                    alpha: orbitAlpha
                )
            }
            drawHaloRingFront(
                in: ctx,
                rx: rx,
                ry: ry,
                tiltMix: tiltMix,
                palette: palette,
                isDarkMode: isDarkMode,
                alpha: alpha
            )
            if orbitAlpha > 0.01 && !reduceMotion && !orbitInBack {
                drawOrbitingStarAndComet(
                    in: ctx,
                    rx: rx,
                    ry: ry,
                    headAngle: headAngle,
                    tailSpan: CGFloat(snap.tailArcSpan),
                    tailDirection: CGFloat(snap.tailDirection),
                    palette: palette,
                    isDarkMode: isDarkMode,
                    alpha: orbitAlpha
                )
            }
        }

        // 5. 阶段 1 微星启明（0.00..0.30 长大 2.0→5.4pt，随织环顶点 (0, -ry) 移动，0.42..0.68 无缝淡出融入光环）
        let seedAlpha = CGFloat(snap.seedStarAlpha * snap.slotVisibility)
        if seedAlpha > 0.005 && !reduceMotion {
            let apex = CGPoint(x: 0, y: -ry)
            drawFourPointStar(
                in: ctx,
                at: apex,
                radius: CGFloat(snap.seedStarRadius),
                color: palette.core.withAlpha(Double(seedAlpha)),
                glowColor: palette.mid.withAlpha(Double(seedAlpha * 0.85))
            )
        }

        ctx.restoreGState()
    }

    // MARK: - Pulling & Orbit Drawing

    private func drawOverBrightProtectiveVignette(
        in ctx: CGContext,
        center: CGPoint,
        rx: CGFloat,
        alpha: CGFloat
    ) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        let vignetteColors = [
            UIColor.black.withAlphaComponent(0.28 * alpha).cgColor,
            UIColor.black.withAlphaComponent(0.11 * alpha).cgColor,
            UIColor.clear.cgColor
        ] as CFArray
        if let radial = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: vignetteColors,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.scaleBy(x: 1.55, y: 0.90)
            ctx.drawRadialGradient(
                radial,
                startCenter: .zero,
                startRadius: 0,
                endCenter: .zero,
                endRadius: rx * 1.48,
                options: []
            )
        }
        ctx.restoreGState()
    }

    private func drawCenterSoftGlow(
        in ctx: CGContext,
        radius: CGFloat,
        palette: AngelHaloPalette,
        isDarkMode: Bool,
        alpha: CGFloat
    ) {
        ctx.saveGState()
        let strength = isDarkMode ? 0.52 : 0.30
        let colors = [
            uiColor(palette.core.withAlpha(Double(alpha) * strength * 0.72)).cgColor,
            uiColor(palette.mid.withAlpha(Double(alpha) * strength * 0.45)).cgColor,
            uiColor(palette.outer.withAlpha(Double(alpha) * strength * 0.16)).cgColor,
            uiColor(palette.outer.withAlpha(0)).cgColor
        ] as CFArray
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: [0.0, 0.38, 0.74, 1.0]
        ) {
            ctx.scaleBy(x: 1.18, y: 0.78)
            ctx.drawRadialGradient(
                gradient,
                startCenter: .zero,
                startRadius: 0,
                endCenter: .zero,
                endRadius: radius,
                options: []
            )
        }
        ctx.restoreGState()
    }

    /// 阶段 2（p = 0.16..0.62）：从顶心 -π/2 向左右对称流光织环闭合（0° → 360°）。
    private func drawWeavingHaloWings(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        weaveFrac: CGFloat,
        tiltMix: CGFloat,
        palette: AngelHaloPalette,
        isDarkMode: Bool,
        alpha: CGFloat
    ) {
        let halfSweep = CGFloat.pi * weaveFrac
        let startAngle = -CGFloat.pi * 0.5
        let rightWing = ellipseArcPath(rx: rx, ry: ry, startAngle: startAngle, endAngle: startAngle + halfSweep)
        let leftWing = ellipseArcPath(rx: rx, ry: ry, startAngle: startAngle, endAngle: startAngle - halfSweep)
        let strokeBoost = 0.85 + 0.15 * weaveFrac

        for wing in [rightWing, leftWing] {
            // 柔和底影（浅色/亮图保持通透高对比）
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.addPath(wing)
            let shadowAlpha = CGFloat(palette.contrastShadowOpacity) * alpha * (isDarkMode ? 0.34 : 0.26)
            ctx.setStrokeColor(UIColor.black.withAlphaComponent(shadowAlpha).cgColor)
            ctx.setLineWidth((isDarkMode ? 5.2 : 4.8) * strokeBoost)
            ctx.strokePath()
            ctx.restoreGState()

            // 外层圣光珊瑚羽化
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.addPath(wing)
            ctx.setStrokeColor(uiColor(palette.outer.withAlpha(palette.glowOpacity * 0.78 * Double(alpha))).cgColor)
            ctx.setLineWidth((isDarkMode ? 4.4 : 3.8) * strokeBoost)
            ctx.setShadow(
                offset: .zero,
                blur: isDarkMode ? 8.5 : 4.0,
                color: uiColor(palette.outer.withAlpha(palette.glowOpacity * Double(alpha))).cgColor
            )
            ctx.strokePath()
            ctx.restoreGState()

            // 中层香槟金
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.addPath(wing)
            ctx.setStrokeColor(uiColor(palette.mid.withAlpha(Double(alpha) * 0.92)).cgColor)
            ctx.setLineWidth((isDarkMode ? 2.8 : 2.9) * strokeBoost)
            ctx.strokePath()
            ctx.restoreGState()

            // 暖白金亮核
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.addPath(wing)
            ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(alpha) * (0.86 + 0.14 * Double(tiltMix)))).cgColor)
            ctx.setLineWidth((isDarkMode ? 1.4 : 1.25) * strokeBoost)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 双翼织环前沿柔光微珠（在接近闭合时平滑融进底心环绕星）
        let tipFade = alpha * (1.0 - CGFloat(AngelHaloCompletionSnapshot.smoothstep(0.84, 1.0, Double(weaveFrac))))
        if tipFade > 0.02 {
            let rightTip = CGPoint(x: cos(startAngle + halfSweep) * rx, y: sin(startAngle + halfSweep) * ry)
            let leftTip = CGPoint(x: cos(startAngle - halfSweep) * rx, y: sin(startAngle - halfSweep) * ry)
            for tip in [rightTip, leftTip] {
                let r: CGFloat = 2.1
                ctx.saveGState()
                ctx.setFillColor(uiColor(palette.core.withAlpha(Double(tipFade))).cgColor)
                ctx.setShadow(
                    offset: .zero,
                    blur: isDarkMode ? 5.0 : 2.8,
                    color: uiColor(palette.mid.withAlpha(Double(tipFade * 0.9))).cgColor
                )
                ctx.fillEllipse(in: CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2))
                ctx.restoreGState()
            }
        }
    }

    private func drawShockwave(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        progress: CGFloat,
        visibility: CGFloat
    ) {
        let eased = 1.0 - pow(1.0 - progress, 2.4)
        let expand: CGFloat = 1.0 + eased * 1.45
        let waveAlpha = max(0, (1.0 - eased) * 0.95) * visibility
        guard waveAlpha > 0.01 else { return }
        let rect = CGRect(x: -rx * expand, y: -ry * expand, width: rx * expand * 2, height: ry * expand * 2)

        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.outer.withAlpha(Double(waveAlpha * 0.82))).cgColor)
        ctx.setLineWidth(max(1.0, 3.2 * (1.0 - eased)))
        ctx.setShadow(
            offset: .zero,
            blur: 8.0,
            color: uiColor(palette.outer.withAlpha(Double(waveAlpha * 0.85))).cgColor
        )
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(waveAlpha))).cgColor)
        ctx.setLineWidth(max(0.7, 1.6 * (1.0 - eased)))
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private func drawHaloRingBackAndAura(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        tiltMix: CGFloat,
        palette: AngelHaloPalette,
        isDarkMode: Bool,
        alpha: CGFloat
    ) {
        let ellipseRect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)

        // 1. 高对比底影
        ctx.saveGState()
        let shadowColor = UIColor.black.withAlphaComponent(CGFloat(palette.contrastShadowOpacity) * alpha * (isDarkMode ? 0.38 : 0.28))
        ctx.setStrokeColor(shadowColor.cgColor)
        ctx.setLineWidth(isDarkMode ? 5.8 : 5.2)
        ctx.strokeEllipse(in: ellipseRect.offsetBy(dx: 0, dy: 0.9))
        ctx.restoreGState()

        // 2. 双层圣光羽化外晕
        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.outer.withAlpha(palette.glowOpacity * 0.56 * Double(alpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 7.0 : 5.2)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 13.5 : 6.2,
            color: uiColor(palette.outer.withAlpha(palette.glowOpacity * Double(alpha))).cgColor
        )
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.outer.withAlpha(palette.glowOpacity * 0.90 * Double(alpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 4.4 : 3.8)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 6.2 : 3.0,
            color: uiColor(palette.mid.withAlpha(palette.glowOpacity * 0.84 * Double(alpha))).cgColor
        )
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        // 3. 后弧（随 tiltMix 退入柔和远景，突出 3D 景深）
        let backArc = ellipseArcPath(rx: rx, ry: ry, startAngle: .pi, endAngle: .pi * 2)
        let backDepthAlpha = 0.94 - 0.16 * Double(tiltMix)
        let backWidthMid = (isDarkMode ? 3.0 : 3.0) - 0.55 * tiltMix
        let backWidthCore = (isDarkMode ? 1.45 : 1.30) - 0.35 * tiltMix

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.addPath(backArc)
        ctx.setStrokeColor(uiColor(palette.mid.withAlpha(Double(alpha) * backDepthAlpha)).cgColor)
        ctx.setLineWidth(backWidthMid)
        ctx.strokePath()
        ctx.addPath(backArc)
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(alpha) * (backDepthAlpha - 0.08))).cgColor)
        ctx.setLineWidth(backWidthCore)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawHaloRingFront(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        tiltMix: CGFloat,
        palette: AngelHaloPalette,
        isDarkMode: Bool,
        alpha: CGFloat
    ) {
        let frontArc = ellipseArcPath(rx: rx, ry: ry, startAngle: 0, endAngle: .pi)
        let frontWidthMid = (isDarkMode ? 3.0 : 3.0) + 0.55 * tiltMix
        let frontWidthCore = (isDarkMode ? 1.45 : 1.30) + 0.42 * tiltMix

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.addPath(frontArc)
        ctx.setStrokeColor(uiColor(palette.mid.withAlpha(Double(alpha))).cgColor)
        ctx.setLineWidth(frontWidthMid)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 4.5 : 2.2,
            color: uiColor(palette.core.withAlpha(Double(alpha) * 0.75)).cgColor
        )
        ctx.strokePath()
        ctx.addPath(frontArc)
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(alpha))).cgColor)
        ctx.setLineWidth(frontWidthCore)
        ctx.strokePath()
        ctx.restoreGState()

        if !isDarkMode {
            ctx.saveGState()
            ctx.addPath(frontArc)
            ctx.setStrokeColor(uiColor(palette.metallicRim.withAlpha(Double(alpha) * 0.55)).cgColor)
            ctx.setLineWidth(0.85)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private func ellipseArcPath(rx: CGFloat, ry: CGFloat, startAngle: CGFloat, endAngle: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let steps = 28
        for s in 0...steps {
            let theta = startAngle + (endAngle - startAngle) * (CGFloat(s) / CGFloat(steps))
            let px = cos(theta) * rx
            let py = sin(theta) * ry
            if s == 0 { path.move(to: CGPoint(x: px, y: py)) }
            else { path.addLine(to: CGPoint(x: px, y: py)) }
        }
        return path
    }

    /// 3D 环绕星与自适应速度/方向丝绸彗尾（前大亮 depthScale/depthAlpha、后小柔真 3D 景深）。
    private func drawOrbitingStarAndComet(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        headAngle: CGFloat,
        tailSpan: CGFloat,
        tailDirection: CGFloat,
        palette: AngelHaloPalette,
        isDarkMode: Bool,
        alpha: CGFloat
    ) {
        let segments = max(8, Int((tailSpan * 12).rounded()))
        let effectiveDir: CGFloat = abs(tailDirection) < 0.05 ? 1.0 : tailDirection

        ctx.saveGState()
        ctx.setLineCap(.round)
        for i in 0..<segments {
            let t0 = CGFloat(i) / CGFloat(segments)
            let t1 = CGFloat(i + 1) / CGFloat(segments)
            let a0 = headAngle - effectiveDir * tailSpan * (1.0 - t0)
            let a1 = headAngle - effectiveDir * tailSpan * (1.0 - t1)

            let p0 = CGPoint(x: cos(a0) * rx, y: sin(a0) * ry)
            let p1 = CGPoint(x: cos(a1) * rx, y: sin(a1) * ry)
            let depth01 = 0.5 + 0.5 * sin(a1)
            let depthAlpha = 0.48 + 0.52 * depth01
            let depthWidth = 0.72 + 0.38 * depth01
            let segAlpha = Double(alpha * pow(t1, 1.65) * depthAlpha)

            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let color = palette.mid.blending(with: palette.core, amount: Double(t1)).withAlpha(segAlpha)
            ctx.setStrokeColor(uiColor(color).cgColor)
            ctx.setLineWidth((1.05 + 2.55 * t1) * depthWidth)
            if t1 > 0.62 {
                ctx.setShadow(
                    offset: .zero,
                    blur: (isDarkMode ? 6.0 : 3.2) * t1 * depthAlpha,
                    color: uiColor(palette.core.withAlpha(segAlpha * 0.9)).cgColor
                )
            } else {
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 环绕星本体（真实 3D 前大亮、后小柔）
        let headSin = sin(headAngle)
        let depth01 = 0.5 + 0.5 * headSin
        let depthScale = 0.62 + 0.52 * depth01
        let depthAlpha = 0.48 + 0.52 * depth01
        let headPoint = CGPoint(x: cos(headAngle) * rx, y: sin(headAngle) * ry)
        let flareRadius = 7.4 * depthScale

        drawFourPointStar(
            in: ctx,
            at: headPoint,
            radius: flareRadius,
            color: palette.core.withAlpha(Double(alpha * depthAlpha)),
            glowColor: palette.outer.withAlpha(Double(alpha * depthAlpha * (isDarkMode ? 0.92 : 0.68)))
        )
    }

    // MARK: - Completion Drawing: 收尾 1「无缝旋星 + 尾韵随收」

    private func drawSeamlessSpiralPearlCompletion(
        in ctx: CGContext,
        palette: AngelHaloPalette,
        isDarkMode: Bool
    ) {
        let snap = physics.completionSnapshot(reduceMotion: reduceMotion)
        let travelVis = CGFloat(physics.slotVisibility())
        guard travelVis > 0.004 else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY + CGFloat(snap.bobY))

        if reduceMotion {
            let alpha = CGFloat(snap.ringAlpha) * travelVis
            guard alpha > 0.004 else { return }
            let rx = (Self.haloSize.width * 0.5) * CGFloat(snap.ringScale)
            let ry = rx * CGFloat(snap.ringAspect)
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(snap.ringTiltDegrees * .pi / 180.0))
            drawHaloRingBackAndAura(in: ctx, rx: rx, ry: ry, tiltMix: 1, palette: palette, isDarkMode: isDarkMode, alpha: alpha)
            drawHaloRingFront(in: ctx, rx: rx, ry: ry, tiltMix: 1, palette: palette, isDarkMode: isDarkMode, alpha: alpha)
            ctx.restoreGState()
            return
        }

        let finaleOuter = palette.usesDualToneCompletion ? palette.sparkleSecondary : palette.outer
        let finaleMid = palette.usesDualToneCompletion
            ? palette.sparkleSecondary.blending(with: palette.core, amount: isDarkMode ? 0.35 : 0.22)
            : palette.mid
        let finaleCore = palette.usesDualToneCompletion
            ? palette.core.blending(with: palette.sparkleSecondary, amount: 0.16)
            : palette.core

        // 0. 悬停环境星尘在 0.00..0.24s 柔和淡出
        if !particles.isEmpty && snap.ambientParticleAlpha > 0.01 {
            drawParticles(
                in: ctx,
                origin: center,
                palette: palette,
                globalAlpha: CGFloat(snap.ambientParticleAlpha) * travelVis
            )
        }

        // ① 原 3D 光环柔和呼气收束（0.00..0.30s）
        if snap.ringAlpha > 0.004 {
            let ringAlpha = CGFloat(snap.ringAlpha) * travelVis
            let rx = (Self.haloSize.width * 0.5) * CGFloat(snap.ringScale)
            let ry = max(2.2, rx * CGFloat(snap.ringAspect))
            if overBrightContent {
                drawOverBrightProtectiveVignette(in: ctx, center: center, rx: rx, alpha: ringAlpha)
            }
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(snap.ringTiltDegrees * .pi / 180.0))
            drawHaloRingBackAndAura(in: ctx, rx: rx, ry: ry, tiltMix: 1, palette: palette, isDarkMode: isDarkMode, alpha: ringAlpha)
            drawHaloRingFront(in: ctx, rx: rx, ry: ry, tiltMix: 1, palette: palette, isDarkMode: isDarkMode, alpha: ringAlpha)
            ctx.restoreGState()
        }

        // ② 正在公转的环绕星本人无缝切入向心螺旋（0.00..0.32s，首帧 u=0 与最后一帧 loading 100% 像素连续）
        if snap.spiralAlpha > 0.004 {
            drawSeamlessOrbitSpiral(
                in: ctx,
                center: center,
                snapshot: snap,
                travelVis: Double(travelVis),
                outer: finaleOuter,
                mid: finaleMid,
                core: finaleCore,
                isDarkMode: isDarkMode
            )
        }

        // ③ 温润柔珠星（0.22..0.46s 完整绽放，0.48..0.80s 尾韵随收温柔上浮消散）
        if snap.starAlpha > 0.004 && snap.starRayLength > 0.1 {
            let starCenter = CGPoint(x: center.x, y: center.y + CGFloat(snap.starFloatY))
            drawWarmPearlStar(
                in: ctx,
                center: starCenter,
                snapshot: snap,
                travelVis: Double(travelVis),
                outer: finaleOuter,
                mid: finaleMid,
                core: finaleCore,
                metallicRim: palette.metallicRim,
                isDarkMode: isDarkMode
            )
        }

        // ④ 5 颗确定性上升星尘（0.28..0.78s 随尾韵温柔上浮，终点彻底归零）
        if snap.elapsedSeconds >= 0.28 && snap.elapsedSeconds <= 0.79 {
            drawCompletionRisingMotes(
                in: ctx,
                center: center,
                elapsedSeconds: snap.elapsedSeconds,
                travelVis: Double(travelVis),
                outer: finaleOuter,
                mid: finaleMid,
                core: finaleCore,
                isDarkMode: isDarkMode
            )
        }
    }

    /// 连续向心螺旋轨迹采样：
    /// 当 `sampleTime >= 0` 时沿向心螺旋收缩；当 `sampleTime < 0`（完成初帧彗尾仍留在原 3D 光环上时）
    /// 沿最后一帧 loading 椭圆轨道精准回溯，保证 `loading → completing` 首帧 100% 像素连续零断层。
    private func seamlessSpiralSample(
        sampleTime: Double,
        startAngle: Double,
        startOmega: Double,
        startTiltDegrees: Double
    ) -> (x: Double, y: Double, sinTheta: Double) {
        if sampleTime >= 0 {
            let u = sampleTime / AngelHaloCompletionSnapshot.spiralDurationSeconds
            let pt = AngelHaloCompletionSnapshot.spiralPoint(
                u: u,
                startAngle: startAngle,
                startOmega: startOmega,
                startTiltDegrees: startTiltDegrees
            )
            return (pt.x, pt.y, sin(pt.theta))
        } else {
            let theta = startAngle + startOmega * sampleTime
            let rx = AngelHaloCompletionSnapshot.restingRadiusX
            let ry = AngelHaloCompletionSnapshot.restingRadiusY
            let localX = cos(theta) * rx
            let localY = sin(theta) * ry
            let tiltRad = startTiltDegrees * .pi / 180.0
            let rotX = localX * cos(tiltRad) - localY * sin(tiltRad)
            let rotY = localX * sin(tiltRad) + localY * cos(tiltRad)
            return (rotX, rotY, sin(theta))
        }
    }

    private func drawSeamlessOrbitSpiral(
        in ctx: CGContext,
        center: CGPoint,
        snapshot snap: AngelHaloCompletionSnapshot,
        travelVis: Double,
        outer: AngelHaloColorRGBA,
        mid: AngelHaloColorRGBA,
        core: AngelHaloColorRGBA,
        isDarkMode: Bool
    ) {
        let startAngle = physics.completionStartAngle
        let startOmega = max(physics.completionStartOmega, AngelHaloPhysicsState.settleMinCoastOmega)
        let startTilt = physics.completionStartTiltDegrees
        let headTime = snap.spiralHeadU * AngelHaloCompletionSnapshot.spiralDurationSeconds
        // 将实时弧长换算为时间回溯窗口，确保 u=0 时彗尾长度与 loading 末帧完全一致。
        let tailTimeSpan = snap.spiralTailArcSpan / max(startOmega, 2.5)
        let segments = 26

        ctx.saveGState()
        ctx.setLineCap(.round)
        for i in 0..<segments {
            let f0 = Double(i) / Double(segments)
            let f1 = Double(i + 1) / Double(segments)
            let t0 = headTime - tailTimeSpan * (1.0 - f0)
            let t1 = headTime - tailTimeSpan * (1.0 - f1)

            let pt0 = seamlessSpiralSample(sampleTime: t0, startAngle: startAngle, startOmega: startOmega, startTiltDegrees: startTilt)
            let pt1 = seamlessSpiralSample(sampleTime: t1, startAngle: startAngle, startOmega: startOmega, startTiltDegrees: startTilt)
            let p0 = CGPoint(x: center.x + CGFloat(pt0.x), y: center.y + CGFloat(pt0.y))
            let p1 = CGPoint(x: center.x + CGFloat(pt1.x), y: center.y + CGFloat(pt1.y))

            let depth01 = 0.5 + 0.5 * pt1.sinTheta
            let depthBlend = 1.0 - snap.spiralHeadU
            let depthAlpha = (0.48 + 0.52 * depth01) * depthBlend + 1.0 * (1.0 - depthBlend)
            let taper = pow(f1, 1.55)
            let segAlpha = snap.spiralAlpha * travelVis * taper * depthAlpha

            if !isDarkMode {
                ctx.beginPath()
                ctx.move(to: p0)
                ctx.addLine(to: p1)
                ctx.setStrokeColor(uiColor(outer.withAlpha(segAlpha * 0.44)).cgColor)
                ctx.setLineWidth(CGFloat(1.4 + 3.0 * taper))
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.strokePath()
            }

            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let outerColor = outer.blending(with: mid, amount: f1 * 0.55).withAlpha(segAlpha * (isDarkMode ? 0.92 : 0.88))
            ctx.setStrokeColor(uiColor(outerColor).cgColor)
            ctx.setLineWidth(CGFloat(1.05 + 2.65 * taper))
            if f1 > 0.55 {
                ctx.setShadow(
                    offset: .zero,
                    blur: CGFloat((isDarkMode ? 6.5 : 3.2) * f1),
                    color: uiColor(outer.withAlpha(segAlpha * (isDarkMode ? 0.85 : 0.50))).cgColor
                )
            } else {
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            ctx.strokePath()

            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let coreColor = mid.blending(with: core, amount: 0.45 + 0.55 * f1).withAlpha(segAlpha)
            ctx.setStrokeColor(uiColor(coreColor).cgColor)
            ctx.setLineWidth(CGFloat(0.6 + 1.35 * taper))
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.strokePath()
        }
        ctx.restoreGState()

        if snap.spiralHeadBeadAlpha > 0.01 {
            let headPt = seamlessSpiralSample(
                sampleTime: headTime,
                startAngle: startAngle,
                startOmega: startOmega,
                startTiltDegrees: startTilt
            )
            let point = CGPoint(x: center.x + CGFloat(headPt.x), y: center.y + CGFloat(headPt.y))
            let depth01 = 0.5 + 0.5 * headPt.sinTheta
            let depthBlend = 1.0 - snap.spiralHeadU
            let depthScale = (0.62 + 0.52 * depth01) * depthBlend + 1.05 * (1.0 - depthBlend)
            let depthAlpha = (0.48 + 0.52 * depth01) * depthBlend + 1.0 * (1.0 - depthBlend)
            let beadAlpha = snap.spiralHeadBeadAlpha * travelVis * depthAlpha

            drawFourPointStar(
                in: ctx,
                at: point,
                radius: CGFloat(7.4 * depthScale),
                color: core.withAlpha(beadAlpha),
                glowColor: outer.withAlpha(beadAlpha * (isDarkMode ? 0.90 : 0.68))
            )
        }
    }

    /// 失败/超时结束态（0.34s 柔和减速轻颤淡出，绝不播庆祝柔珠星或上升星尘）。
    private func drawFailureFadeOut(
        in ctx: CGContext,
        palette: AngelHaloPalette,
        isDarkMode: Bool
    ) {
        let snap = physics.failureSnapshot(reduceMotion: reduceMotion)
        let travelVis = CGFloat(physics.slotVisibility())
        let alpha = CGFloat(snap.alpha) * travelVis
        guard alpha > 0.004 else { return }

        let center = CGPoint(
            x: bounds.midX + CGFloat(snap.tremorX),
            y: bounds.midY + CGFloat(snap.bobY)
        )
        let rx = CGFloat(AngelHaloCompletionSnapshot.restingRadiusX * snap.ringScale)
        let ry = CGFloat(AngelHaloCompletionSnapshot.restingRadiusY * snap.ringScale)
        let tiltRad = CGFloat(physics.completionStartTiltDegrees * .pi / 180.0)

        if overBrightContent {
            drawOverBrightProtectiveVignette(in: ctx, center: center, rx: rx, alpha: alpha)
        }

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: tiltRad)

        drawHaloRingBackAndAura(in: ctx, rx: rx, ry: ry, tiltMix: 1, palette: palette, isDarkMode: isDarkMode, alpha: alpha)
        drawHaloRingFront(in: ctx, rx: rx, ry: ry, tiltMix: 1, palette: palette, isDarkMode: isDarkMode, alpha: alpha)

        if !reduceMotion {
            let starFade = alpha * CGFloat(1.0 - snap.progress * 0.65)
            if starFade > 0.01 {
                drawOrbitingStarAndComet(
                    in: ctx,
                    rx: rx,
                    ry: ry,
                    headAngle: CGFloat(snap.orbitAngle),
                    tailSpan: CGFloat(snap.tailArcSpan),
                    tailDirection: 1.0,
                    palette: palette,
                    isDarkMode: isDarkMode,
                    alpha: starFade
                )
            }
        }
        ctx.restoreGState()
    }

    /// 老板定稿「温润柔珠星（pearl）」：
    /// peakRay = 12.2pt、rx = 0.94 * ry、pinch = max(1.4, 0.17 * rayLen)、无 45° 斜微芒、纯净无涟漪。
    private func drawWarmPearlStar(
        in ctx: CGContext,
        center: CGPoint,
        snapshot snap: AngelHaloCompletionSnapshot,
        travelVis: Double,
        outer: AngelHaloColorRGBA,
        mid: AngelHaloColorRGBA,
        core: AngelHaloColorRGBA,
        metallicRim: AngelHaloColorRGBA,
        isDarkMode: Bool
    ) {
        let rayLen = CGFloat(snap.starRayLength)
        let rx = rayLen * CGFloat(AngelHaloCompletionSnapshot.pearlWidthRatio)
        let ry = rayLen
        let pinch = CGFloat(snap.starPinch)
        let auraR = CGFloat(snap.starAuraRadius)
        let coreR = CGFloat(snap.starCoreRadius)
        let alpha = snap.starAlpha * travelVis
        let flash = snap.dingFlash
        guard alpha > 0.004 else { return }

        if overBrightContent {
            ctx.saveGState()
            let vColors = [
                UIColor.black.withAlphaComponent(CGFloat(0.24 * alpha)).cgColor,
                UIColor.black.withAlphaComponent(CGFloat(0.08 * alpha)).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let radial = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: vColors,
                locations: [0.0, 0.55, 1.0]
            ) {
                ctx.drawRadialGradient(
                    radial,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: auraR * 1.15,
                    options: []
                )
            }
            ctx.restoreGState()
        }

        ctx.saveGState()
        let auraColors: [CGColor] = [
            uiColor(core.withAlpha(alpha * (isDarkMode ? (0.48 + 0.28 * flash) : (0.34 + 0.20 * flash)))).cgColor,
            uiColor(mid.withAlpha(alpha * (isDarkMode ? (0.36 + 0.16 * flash) : (0.28 + 0.12 * flash)))).cgColor,
            uiColor(outer.withAlpha(alpha * (isDarkMode ? 0.18 : 0.14))).cgColor,
            uiColor(outer.withAlpha(0)).cgColor
        ]
        if let auraGradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: auraColors as CFArray,
            locations: [0.0, 0.34, 0.68, 1.0]
        ) {
            ctx.drawRadialGradient(
                auraGradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: auraR,
                options: []
            )
        }
        ctx.restoreGState()

        let starPath = pearlFourPointStarPath(center: center, rx: rx, ry: ry, pinch: pinch)

        if !isDarkMode {
            ctx.saveGState()
            ctx.addPath(starPath)
            ctx.setStrokeColor(uiColor(outer.blending(with: metallicRim, amount: 0.35).withAlpha(alpha * 0.85)).cgColor)
            ctx.setLineWidth(1.6)
            ctx.setLineJoin(.round)
            ctx.setShadow(
                offset: CGSize(width: 0, height: 0.8),
                blur: 3.0,
                color: uiColor(outer.withAlpha(alpha * 0.42)).cgColor
            )
            ctx.strokePath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(starPath)
        let starFill = isDarkMode
            ? mid.blending(with: core, amount: 0.72 + 0.24 * flash)
            : mid.blending(with: core, amount: 0.56 + 0.22 * flash)
        ctx.setFillColor(uiColor(starFill.withAlpha(alpha)).cgColor)
        ctx.setShadow(
            offset: .zero,
            blur: CGFloat((isDarkMode ? 9.5 : 4.5) + 4.5 * flash),
            color: uiColor(outer.withAlpha(alpha * (isDarkMode ? 0.92 : 0.58))).cgColor
        )
        ctx.fillPath()
        ctx.restoreGState()

        let innerPath = pearlFourPointStarPath(center: center, rx: rx * 0.66, ry: ry * 0.66, pinch: pinch * 0.78)
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.setFillColor(uiColor(core.withAlpha(alpha * (0.88 + 0.12 * flash))).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        let pearlColors: [CGColor] = [
            uiColor(AngelHaloPalette.sacredWarmWhite.withAlpha(alpha)).cgColor,
            uiColor(core.withAlpha(alpha * 0.92)).cgColor,
            uiColor(mid.withAlpha(alpha * 0.40)).cgColor,
            uiColor(mid.withAlpha(0)).cgColor
        ]
        if let pearlGradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: pearlColors as CFArray,
            locations: [0.0, 0.45, 0.78, 1.0]
        ) {
            ctx.drawRadialGradient(
                pearlGradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: coreR * 1.45,
                options: []
            )
        }
        ctx.restoreGState()
    }

    private func pearlFourPointStarPath(center: CGPoint, rx: CGFloat, ry: CGFloat, pinch: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let top = CGPoint(x: center.x, y: center.y - ry)
        let right = CGPoint(x: center.x + rx, y: center.y)
        let bottom = CGPoint(x: center.x, y: center.y + ry)
        let left = CGPoint(x: center.x - rx, y: center.y)

        p.move(to: top)
        p.addQuadCurve(to: right, control: CGPoint(x: center.x + pinch, y: center.y - pinch))
        p.addQuadCurve(to: bottom, control: CGPoint(x: center.x + pinch, y: center.y + pinch))
        p.addQuadCurve(to: left, control: CGPoint(x: center.x - pinch, y: center.y + pinch))
        p.addQuadCurve(to: top, control: CGPoint(x: center.x - pinch, y: center.y - pinch))
        p.closeSubpath()
        return p
    }

    /// 5 颗确定性上升星尘（0.28..0.78s 随尾韵温柔上浮，终点归零）。
    private func drawCompletionRisingMotes(
        in ctx: CGContext,
        center: CGPoint,
        elapsedSeconds t: Double,
        travelVis: Double,
        outer: AngelHaloColorRGBA,
        mid: AngelHaloColorRGBA,
        core: AngelHaloColorRGBA,
        isDarkMode: Bool
    ) {
        let specs: [(Double, Double, Double, Double, Double, Double, Double)] = [
            (-14.5,  2.0, 0.28, 0.74, 24.0, -1.6, 1.55),
            ( -6.8, -1.5, 0.30, 0.76, 30.0,  1.1, 1.95),
            (  1.2, -3.0, 0.29, 0.78, 34.0, -0.8, 1.70),
            (  8.4, -0.8, 0.32, 0.77, 27.0,  1.4, 2.05),
            ( 15.2,  2.5, 0.34, 0.75, 22.0, -1.2, 1.45)
        ]

        for spec in specs {
            let (x0, y0, t0, t1, rise, drift, radius) = spec
            guard t >= t0 && t <= t1 else { continue }
            let local = (t - t0) / max(0.01, t1 - t0)
            let easeRise = 1.0 - pow(1.0 - local, 2.2)
            let fadeIn = AngelHaloCompletionSnapshot.smoothstep(0.0, 0.16, local)
            let fadeOut = 1.0 - AngelHaloCompletionSnapshot.smoothstep(0.55, 1.0, local)
            let moteAlpha = fadeIn * fadeOut * travelVis
            guard moteAlpha > 0.01 else { continue }

            let x = center.x + CGFloat(x0 + drift * easeRise)
            let y = center.y + CGFloat(y0 - rise * easeRise)
            let r = CGFloat(radius * (1.0 - 0.25 * local))

            ctx.saveGState()
            let fillColor = isDarkMode
                ? core.blending(with: mid, amount: 0.30).withAlpha(moteAlpha)
                : mid.blending(with: outer, amount: 0.35).withAlpha(moteAlpha)
            ctx.setFillColor(uiColor(fillColor).cgColor)
            ctx.setShadow(
                offset: .zero,
                blur: isDarkMode ? 4.5 : 2.5,
                color: uiColor(outer.withAlpha(moteAlpha * (isDarkMode ? 0.85 : 0.55))).cgColor
            )
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            ctx.restoreGState()
        }
    }

    private func drawParticles(
        in ctx: CGContext,
        origin: CGPoint,
        palette: AngelHaloPalette,
        globalAlpha: CGFloat
    ) {
        for particle in particles {
            let progress = particle.age / max(0.01, particle.lifetime)
            let fadeIn = min(1.0, progress / 0.14)
            let fadeOut = max(0.0, 1.0 - max(0, (progress - 0.38) / 0.62))
            let pAlpha = fadeIn * fadeOut * Double(globalAlpha)
            guard pAlpha > 0.02 else { continue }

            let color = particle.isEmerald ? palette.sparkleSecondary : palette.sparklePrimary
            let center = CGPoint(x: origin.x + particle.x, y: origin.y + particle.y)

            if particle.radius >= 2.0 {
                drawFourPointStar(
                    in: ctx,
                    at: center,
                    radius: particle.radius * 1.85,
                    color: palette.core.withAlpha(pAlpha),
                    glowColor: color.withAlpha(pAlpha * 0.85)
                )
            } else {
                let rect = CGRect(
                    x: center.x - particle.radius,
                    y: center.y - particle.radius,
                    width: particle.radius * 2,
                    height: particle.radius * 2
                )
                ctx.saveGState()
                ctx.setFillColor(uiColor(palette.core.blending(with: color, amount: 0.35).withAlpha(pAlpha)).cgColor)
                ctx.setShadow(
                    offset: .zero,
                    blur: 4.5,
                    color: uiColor(color.withAlpha(pAlpha * 0.9)).cgColor
                )
                ctx.fillEllipse(in: rect)
                ctx.restoreGState()
            }
        }
    }

    private func drawFourPointStar(
        in ctx: CGContext,
        at point: CGPoint,
        radius: CGFloat,
        color: AngelHaloColorRGBA,
        glowColor: AngelHaloColorRGBA
    ) {
        let inner = radius * 0.22
        let path = CGMutablePath()
        path.move(to: CGPoint(x: point.x, y: point.y - radius))
        path.addLine(to: CGPoint(x: point.x + inner, y: point.y - inner))
        path.addLine(to: CGPoint(x: point.x + radius, y: point.y))
        path.addLine(to: CGPoint(x: point.x + inner, y: point.y + inner))
        path.addLine(to: CGPoint(x: point.x, y: point.y + radius))
        path.addLine(to: CGPoint(x: point.x - inner, y: point.y + inner))
        path.addLine(to: CGPoint(x: point.x - radius, y: point.y))
        path.addLine(to: CGPoint(x: point.x - inner, y: point.y - inner))
        path.closeSubpath()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(uiColor(color).cgColor)
        ctx.setShadow(offset: .zero, blur: 3.5, color: uiColor(glowColor).cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func uiColor(_ rgba: AngelHaloColorRGBA) -> UIColor {
        UIColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
    }
}
#endif
