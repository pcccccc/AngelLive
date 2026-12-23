#if os(iOS)
import UIKit
#if canImport(CoreMotion)
import CoreMotion
#endif

/// 纯 UIKit 120Hz 渲染的「3D Angel Halo v4」自定义下拉刷新视图。
/// 零文字、零白底圆盘、零毛玻璃底托；有效光环占位约 42 × 24pt。
@MainActor
public final class AngelHaloRefreshView: UIView {
    /// 光环本体有效尺寸（42 × 24pt），整体画布适当外扩以容纳垂直星尘与 -7° 冲击波而不裁切。
    public static let haloSize = CGSize(width: 42, height: 24)
    public static let canvasSize = CGSize(width: 120, height: 68)

    public var themeAccentProvider: (() -> AngelHaloColorRGBA?)?
    public var overBrightContent: Bool = false {
        didSet {
            guard oldValue != overBrightContent else { return }
            setNeedsDisplay()
        }
    }

    public private(set) var physics = AngelHaloPhysicsState()

    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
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
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        contentMode = .redraw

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
            self.setNeedsDisplay()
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
            setNeedsDisplay()
        }
    }

    // MARK: - Public Driving API (120Hz Synchronous)

    public func updatePull(distance: CGFloat, isDragging: Bool) {
        let previousPhase = physics.phase
        let haptics = physics.updatePull(
            distance: Double(distance),
            isDragging: isDragging,
            reduceMotion: reduceMotion
        )
        if previousPhase == .idle && physics.phase != .idle {
            softHaptic.prepare()
            rigidHaptic.prepare()
        }
        fire(haptics)
        if haptics.contains(.igniteThreshold) && !reduceMotion {
            spawnIgnitionBurst(count: 9, emeraldCount: 0)
        }
        reconcileDisplayLink()
        setNeedsDisplay()
    }

    public func beginRefreshing() {
        let wasArmed = physics.phase == .armed
        physics.beginRefreshing(reduceMotion: reduceMotion)
        if !wasArmed && !reduceMotion {
            spawnIgnitionBurst(count: 8, emeraldCount: 0)
        }
        reconcileDisplayLink()
        setNeedsDisplay()
    }

    public func endRefreshing(hasNewlyLiveRooms: Bool = false) {
        stopGyroIfNeeded()
        let haptics = physics.endRefreshing(
            hasNewlyLiveRooms: hasNewlyLiveRooms,
            reduceMotion: reduceMotion
        )
        fire(haptics)
        if !reduceMotion {
            let total = physics.completionStardustCount
            let emeraldCount = hasNewlyLiveRooms ? 4 : 0
            spawnCompletionBurst(count: total, emeraldCount: emeraldCount)
        }
        reconcileDisplayLink()
        setNeedsDisplay()
    }

    public func reset() {
        stopGyroIfNeeded()
        particles.removeAll()
        physics.resetToIdle()
        stopDisplayLink()
        setNeedsDisplay()
    }

    // MARK: - Notifications

    @objc private func handleReduceMotionChange() {
        reduceMotion = UIAccessibility.isReduceMotionEnabled
        if reduceMotion {
            stopGyroIfNeeded()
            particles.removeAll()
        }
        reconcileDisplayLink()
        setNeedsDisplay()
    }

    @objc private func handleAppWillResignActive() {
        stopGyroIfNeeded()
        stopDisplayLink()
    }

    // MARK: - Haptics

    private func fire(_ events: [AngelHaloHapticEvent]) {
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
        guard window != nil else {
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

        physics.advance(dt: dt, reduceMotion: reduceMotion)
        updateGyroLifecycle()
        stepParticles(dt: dt)

        if !physics.needsActiveDisplayLink && particles.isEmpty {
            stopDisplayLink()
        }
        setNeedsDisplay()
    }

    // MARK: - CoreMotion 30Hz Gyro Easter Egg

    private func updateGyroLifecycle() {
        if physics.shouldEnableGyro(reduceMotion: reduceMotion), window != nil {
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
                // 左右倾斜由 gravity.x 映射至 [-1, 1]（0.45g 满偏转 ±4°）。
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
        let halfW = Self.haloSize.width * 0.48
        for i in 0..<count {
            let spread = (Double(i) / Double(max(1, count - 1))) * 2.0 - 1.0
            let jitter = (nextUnitRandom() - 0.5) * 0.28
            let x = CGFloat((spread + jitter) * Double(halfW))
            let y = CGFloat((nextUnitRandom() - 0.5) * 4.5)
            // 笔直向上迸发（仅极小水平扰动，呈现垂直重力 vs -7° 光环斜角的立体反差）
            let vx = CGFloat((nextUnitRandom() - 0.5) * 4.0)
            let vy = CGFloat(-(26.0 + nextUnitRandom() * 24.0))
            let lifetime = 0.42 + nextUnitRandom() * 0.28
            let radius = CGFloat(0.9 + nextUnitRandom() * 0.9)
            particles.append(StardustParticle(
                x: x, y: y, vx: vx, vy: vy,
                age: 0, lifetime: lifetime, radius: radius,
                isEmerald: i < emeraldCount
            ))
        }
    }

    private func spawnCompletionBurst(count: Int, emeraldCount: Int) {
        let halfW = Self.haloSize.width * 0.56
        for i in 0..<count {
            let spread = (Double(i) / Double(max(1, count - 1))) * 2.0 - 1.0
            let x = CGFloat(spread * Double(halfW))
            let y = CGFloat((nextUnitRandom() - 0.5) * 5.0)
            let vx = CGFloat((nextUnitRandom() - 0.5) * 5.0)
            let vy = CGFloat(-(24.0 + nextUnitRandom() * 26.0))
            let lifetime = 0.36 + nextUnitRandom() * 0.24
            let radius = CGFloat(1.0 + nextUnitRandom() * 0.9)
            particles.append(StardustParticle(
                x: x, y: y, vx: vx, vy: vy,
                age: 0, lifetime: lifetime, radius: radius,
                isEmerald: i < emeraldCount
            ))
        }
    }

    private func stepParticles(dt: Double) {
        if physics.phase == .refreshing && !reduceMotion {
            stardustSpawnAccumulator += dt
            if stardustSpawnAccumulator >= 0.14 {
                stardustSpawnAccumulator = 0
                if particles.count < 10 {
                    let halfW = Self.haloSize.width * 0.44
                    let x = CGFloat((nextUnitRandom() * 2.0 - 1.0) * Double(halfW))
                    let y = CGFloat((nextUnitRandom() - 0.5) * 4.0)
                    particles.append(StardustParticle(
                        x: x, y: y,
                        vx: CGFloat((nextUnitRandom() - 0.5) * 2.2),
                        vy: CGFloat(-(16.0 + nextUnitRandom() * 14.0)),
                        age: 0,
                        lifetime: 0.72 + nextUnitRandom() * 0.36,
                        radius: CGFloat(0.8 + nextUnitRandom() * 0.75),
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
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let alpha = CGFloat(physics.overallAlpha(reduceMotion: reduceMotion))
        guard alpha > 0.005 || !particles.isEmpty else { return }

        let isDarkMode = traitCollection.userInterfaceStyle == .dark
        let palette = AngelHaloPalette.resolve(
            themeAccent: themeAccentProvider?(),
            isDarkMode: isDarkMode,
            overBrightContent: overBrightContent,
            hasNewlyLiveRooms: physics.hasNewlyLiveRooms
        )

        let center = CGPoint(
            x: bounds.midX,
            y: bounds.midY + CGFloat(physics.hoverOffsetY(reduceMotion: reduceMotion))
        )
        let scale = CGFloat(physics.scaleFactor(reduceMotion: reduceMotion))

        // 1. 垂直上升星尘（不受光环 -7° 倾斜影响，呈现垂直重力立体反差）
        if !particles.isEmpty && !reduceMotion {
            drawParticles(in: ctx, origin: center, palette: palette, globalAlpha: max(alpha, 0.25))
        }

        guard alpha > 0.005 else { return }

        // 2. 聚星成环阶段（0 → 0.42）的 4 颗旋聚微星
        if physics.phase == .gathering && !reduceMotion {
            drawGatheringStars(in: ctx, center: center, palette: palette, alpha: alpha)
        }

        // 3. 光环本体（沿 -7° 平面及 3D 俯仰透视）
        let tiltRad = CGFloat(physics.tiltDegrees(reduceMotion: reduceMotion) * .pi / 180.0)
        let pitchRad = CGFloat(physics.pitchDegrees(reduceMotion: reduceMotion) * .pi / 180.0)
        let radiusX = (Self.haloSize.width * 0.5) * scale
        // 3D 透视短轴：pitch 0° 为竖立微光环（半径约 10.5pt），翻平至 73.5° 约为 6.2pt 椭圆。
        let uprightRadius: CGFloat = 10.2 * scale
        let pitchCos = max(0.10, cos(pitchRad))
        let rx: CGFloat
        let ry: CGFloat
        if physics.phase == .gathering && !reduceMotion {
            let local = CGFloat(min(max(physics.normalizedProgress / AngelHaloPhysicsState.flipNormalizedProgress, 0), 1))
            rx = uprightRadius * (0.65 + 0.35 * local)
            ry = uprightRadius * (0.65 + 0.35 * local)
        } else {
            let flipMix = CGFloat(min(max(pitchRad / (CGFloat(AngelHaloPhysicsState.targetPitchDegrees) * .pi / 180.0), 0), 1))
            rx = uprightRadius + (radiusX - uprightRadius) * flipMix
            ry = max(2.2, (uprightRadius + (Self.haloSize.height * 0.5 * scale - uprightRadius) * flipMix) * (1.0 - 0.52 * (1.0 - pitchCos)))
        }

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: tiltRad)

        // 3a. 圣光点燃冲击波（沿 -7° 平面向外扩散的一圈极薄光环）
        if physics.shockwaveProgress > 0 && !reduceMotion {
            drawShockwave(in: ctx, rx: rx, ry: ry, palette: palette, progress: CGFloat(physics.shockwaveProgress))
        }

        // 3b. 天使光环主体（外晕 + 高对比金属描边 + 暖白金发光内芯）
        drawHaloRing(
            in: ctx,
            rx: rx,
            ry: ry,
            palette: palette,
            isDarkMode: isDarkMode,
            alpha: alpha
        )

        // 3c. 悬停刷新态：丝绸流光带绕环公转（1.15s/圈）+ 过前沿四角星芒
        if physics.phase == .refreshing && !reduceMotion {
            drawSilkOrbitRibbon(in: ctx, rx: rx, ry: ry, palette: palette, alpha: alpha)
        }

        // 3d. 完成态横闪飞升（沿 -7° 斜面水平星芒横闪；有新开播主播时呈暖金 + 翠绿双色微芒）
        if physics.phase == .completing && !reduceMotion {
            drawCompletionSweep(in: ctx, rx: rx, ry: ry, palette: palette, progress: CGFloat(physics.completionProgress))
        }

        ctx.restoreGState()
    }

    private func drawGatheringStars(
        in ctx: CGContext,
        center: CGPoint,
        palette: AngelHaloPalette,
        alpha: CGFloat
    ) {
        let local = CGFloat(min(max(physics.normalizedProgress / AngelHaloPhysicsState.flipNormalizedProgress, 0), 1))
        let eased = 1.0 - pow(1.0 - local, 2.2)
        let startRadius: CGFloat = 24.0
        let endRadius: CGFloat = 10.2
        let currentRadius = startRadius + (endRadius - startRadius) * eased
        let swirlAngle = eased * .pi * 1.15
        let starAlpha = alpha * (1.0 - 0.55 * eased)

        for i in 0..<4 {
            let angle = CGFloat(i) * (.pi * 0.5) + swirlAngle
            let point = CGPoint(
                x: center.x + cos(angle) * currentRadius,
                y: center.y + sin(angle) * currentRadius
            )
            let size: CGFloat = 2.6 + (1.0 - eased) * 1.8
            drawFourPointStar(
                in: ctx,
                at: point,
                radius: size,
                color: palette.core.withAlpha(Double(starAlpha)),
                glowColor: palette.mid.withAlpha(Double(starAlpha * 0.6))
            )
        }
    }

    private func drawShockwave(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        progress: CGFloat
    ) {
        let eased = 1.0 - pow(1.0 - progress, 2.6)
        let expand: CGFloat = 1.0 + eased * 1.15
        let waveAlpha = max(0, (1.0 - eased) * 0.85)
        let rect = CGRect(x: -rx * expand, y: -ry * expand, width: rx * expand * 2, height: ry * expand * 2)

        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(waveAlpha))).cgColor)
        ctx.setLineWidth(max(0.6, 1.8 * (1.0 - eased)))
        ctx.setShadow(
            offset: .zero,
            blur: 4.5,
            color: uiColor(palette.outer.withAlpha(Double(waveAlpha * 0.7))).cgColor
        )
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private func drawHaloRing(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        isDarkMode: Bool,
        alpha: CGFloat
    ) {
        let ellipseRect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
        let ringRevealAlpha: CGFloat
        if physics.phase == .gathering && !reduceMotion {
            let local = CGFloat(min(max(physics.normalizedProgress / AngelHaloPhysicsState.flipNormalizedProgress, 0), 1))
            ringRevealAlpha = alpha * max(0.15, pow(local, 1.5))
        } else {
            ringRevealAlpha = alpha
        }

        // 浅色/亮图上的克制高对比底影，确保光环轮廓干净通透不发虚。
        ctx.saveGState()
        let shadowColor = UIColor.black.withAlphaComponent(CGFloat(palette.contrastShadowOpacity) * ringRevealAlpha * (isDarkMode ? 0.35 : 0.24))
        ctx.setStrokeColor(shadowColor.cgColor)
        ctx.setLineWidth(isDarkMode ? 4.4 : 4.0)
        ctx.strokeEllipse(in: ellipseRect.offsetBy(dx: 0, dy: 0.6))
        ctx.restoreGState()

        // 外晕光带（浅色模式收紧模糊半径与透明度，深色模式圣光柔和外溢）
        ctx.saveGState()
        let outerWidth: CGFloat = isDarkMode ? 3.8 : 3.2
        ctx.setStrokeColor(uiColor(palette.outer.withAlpha(palette.glowOpacity * Double(ringRevealAlpha))).cgColor)
        ctx.setLineWidth(outerWidth)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 7.5 : 3.2,
            color: uiColor(palette.outer.withAlpha(palette.glowOpacity * Double(ringRevealAlpha))).cgColor
        )
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        // 香槟金/主题金属中层环身
        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.mid.withAlpha(Double(ringRevealAlpha) * 0.96)).cgColor)
        ctx.setLineWidth(isDarkMode ? 2.5 : 2.6)
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        // 暖白金发光内芯（前沿微亮模拟 3D 近大远小）
        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(ringRevealAlpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 1.35 : 1.15)
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        // 浅色模式金属细高光描边（前弧）
        if !isDarkMode {
            ctx.saveGState()
            let frontArc = CGMutablePath()
            let steps = 24
            for s in 0...steps {
                let theta = CGFloat(s) / CGFloat(steps) * .pi
                let px = cos(theta) * rx
                let py = sin(theta) * ry
                if s == 0 { frontArc.move(to: CGPoint(x: px, y: py)) }
                else { frontArc.addLine(to: CGPoint(x: px, y: py)) }
            }
            ctx.addPath(frontArc)
            ctx.setStrokeColor(uiColor(palette.metallicRim.withAlpha(Double(ringRevealAlpha) * 0.45)).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private func drawSilkOrbitRibbon(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        alpha: CGFloat
    ) {
        let headAngle = CGFloat(physics.orbitPhase * 2.0 * .pi)
        let segments = 18
        let arcSpan: CGFloat = 1.45 // ~83° 丝绸流光拖尾

        ctx.saveGState()
        ctx.setLineCap(.round)
        for i in 0..<segments {
            let t0 = CGFloat(i) / CGFloat(segments)
            let t1 = CGFloat(i + 1) / CGFloat(segments)
            let a0 = headAngle - arcSpan * (1.0 - t0)
            let a1 = headAngle - arcSpan * (1.0 - t1)

            let p0 = CGPoint(x: cos(a0) * rx, y: sin(a0) * ry)
            let p1 = CGPoint(x: cos(a1) * rx, y: sin(a1) * ry)
            let depthFactor = 0.65 + 0.35 * max(0, sin(a1)) // 前沿更亮更实
            let segAlpha = Double(alpha * t1 * t1 * depthFactor)

            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let color = palette.mid.blending(with: palette.core, amount: Double(t1)).withAlpha(segAlpha)
            ctx.setStrokeColor(uiColor(color).cgColor)
            ctx.setLineWidth(1.0 + 1.8 * t1 * depthFactor)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 丝绸流光头过前沿时绽放四角星芒（sin(headAngle) > 0 为前景弧）
        let frontStrength = max(0, sin(headAngle))
        if frontStrength > 0.12 {
            let headPoint = CGPoint(x: cos(headAngle) * rx, y: sin(headAngle) * ry)
            let flareRadius = (2.6 + 3.8 * frontStrength)
            drawFourPointStar(
                in: ctx,
                at: headPoint,
                radius: flareRadius,
                color: palette.core.withAlpha(Double(alpha * (0.45 + 0.55 * frontStrength))),
                glowColor: palette.sparklePrimary.withAlpha(Double(alpha * frontStrength * 0.7))
            )
        }
    }

    private func drawCompletionSweep(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        progress: CGFloat
    ) {
        // 前 55% 完成一道沿 -7° 斜面扫过的水平星芒横闪
        let sweepPhase = min(max(progress / 0.58, 0), 1)
        let sweepAlpha = sin(sweepPhase * .pi)
        guard sweepAlpha > 0.02 else { return }

        let xPos = (-rx * 1.25) + (rx * 2.5) * sweepPhase
        let halfBeam = rx * 0.92 * (0.65 + 0.35 * sweepAlpha)

        ctx.saveGState()
        let start = CGPoint(x: xPos - halfBeam, y: 0)
        let end = CGPoint(x: xPos + halfBeam, y: 0)

        let colors: [CGColor]
        if palette.usesDualToneCompletion {
            // 新开播彩蛋：暖金 + 翠绿双色微芒
            colors = [
                uiColor(palette.sparkleSecondary.withAlpha(0)).cgColor,
                uiColor(palette.sparkleSecondary.withAlpha(Double(sweepAlpha * 0.85))).cgColor,
                uiColor(palette.core.withAlpha(Double(sweepAlpha))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(Double(sweepAlpha * 0.85))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(0)).cgColor
            ]
        } else {
            colors = [
                uiColor(palette.sparklePrimary.withAlpha(0)).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(Double(sweepAlpha * 0.78))).cgColor,
                uiColor(palette.core.withAlpha(Double(sweepAlpha))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(Double(sweepAlpha * 0.78))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(0)).cgColor
            ]
        }

        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: [0.0, 0.30, 0.50, 0.70, 1.0]
        ) {
            ctx.addRect(CGRect(x: xPos - halfBeam, y: -1.4, width: halfBeam * 2, height: 2.8))
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
        }
        ctx.restoreGState()

        // 横闪中心的锐利四角星芒
        let starColor = palette.usesDualToneCompletion
            ? palette.core.blending(with: palette.sparkleSecondary, amount: 0.25)
            : palette.core
        drawFourPointStar(
            in: ctx,
            at: CGPoint(x: xPos, y: 0),
            radius: 4.5 + 3.5 * sweepAlpha,
            color: starColor.withAlpha(Double(sweepAlpha)),
            glowColor: (palette.usesDualToneCompletion ? palette.sparkleSecondary : palette.mid)
                .withAlpha(Double(sweepAlpha * 0.75))
        )
    }

    private func drawParticles(
        in ctx: CGContext,
        origin: CGPoint,
        palette: AngelHaloPalette,
        globalAlpha: CGFloat
    ) {
        for particle in particles {
            let progress = particle.age / max(0.01, particle.lifetime)
            let fadeIn = min(1.0, progress / 0.18)
            let fadeOut = max(0.0, 1.0 - max(0, (progress - 0.35) / 0.65))
            let pAlpha = fadeIn * fadeOut * Double(globalAlpha)
            guard pAlpha > 0.02 else { continue }

            let color = particle.isEmerald ? palette.sparkleSecondary : palette.sparklePrimary
            let center = CGPoint(x: origin.x + particle.x, y: origin.y + particle.y)
            let rect = CGRect(
                x: center.x - particle.radius,
                y: center.y - particle.radius,
                width: particle.radius * 2,
                height: particle.radius * 2
            )

            ctx.saveGState()
            ctx.setFillColor(uiColor(color.withAlpha(pAlpha)).cgColor)
            ctx.setShadow(
                offset: .zero,
                blur: 2.5,
                color: uiColor(color.withAlpha(pAlpha * 0.7)).cgColor
            )
            ctx.fillEllipse(in: rect)
            ctx.restoreGState()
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
