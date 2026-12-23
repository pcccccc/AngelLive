#if os(iOS)
import UIKit
#if canImport(CoreMotion)
import CoreMotion
#endif

/// 纯 UIKit 120Hz 渲染的「3D Angel Halo v4」自定义下拉刷新视图。
/// 零文字、零白底圆盘、零毛玻璃底托；有效光环占位约 42 × 24pt。
@MainActor
public final class AngelHaloRefreshView: UIView {
    /// 光环本体有效尺寸（48 × 26pt），整体画布大幅外扩至 164 × 120pt 以完整容纳垂直上升星尘、双层光晕与 -7° 冲击波而不裁切。
    public static let haloSize = CGSize(width: 48, height: 26)
    public static let canvasSize = CGSize(width: 164, height: 120)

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
        layer.masksToBounds = false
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
            spawnIgnitionBurst(count: 10, emeraldCount: 0)
        }
        reconcileDisplayLink()
        setNeedsDisplay()
    }

    public func beginRefreshing() {
        let wasArmed = physics.phase == .armed
        physics.beginRefreshing(reduceMotion: reduceMotion)
        if !wasArmed && !reduceMotion {
            spawnIgnitionBurst(count: 10, emeraldCount: 0)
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
        // 精修版 1A「丝带旋星」的 5 颗轻盈上升星尘由完成时间轴 p ∈ [0.46, 0.98] 精确驱动，
        // 在 p = 1.0 严格归零消散，不依赖可能跨过 0.70s 残留的独立粒子定时器。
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

        let previousPhase = physics.phase
        physics.advance(dt: dt, reduceMotion: reduceMotion)
        if previousPhase == .completing && physics.phase == .idle {
            // 完成态在 0.70s 终点严格清空残余环境星尘，保证 0.04s 尾帧与回弹收起 0 残影。
            particles.removeAll()
        }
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
        let halfW = Self.haloSize.width * 0.52
        for i in 0..<count {
            let spread = (Double(i) / Double(max(1, count - 1))) * 2.0 - 1.0
            let jitter = (nextUnitRandom() - 0.5) * 0.24
            let x = CGFloat((spread + jitter) * Double(halfW))
            let y = CGFloat((nextUnitRandom() - 0.5) * 5.0)
            // 笔直向上迸发（仅极小水平扰动，呈现垂直重力 vs -7° 光环斜角的立体反差）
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
        if (physics.phase == .refreshing || physics.phase == .armed) && !reduceMotion {
            stardustSpawnAccumulator += dt
            let interval = physics.phase == .refreshing ? 0.085 : 0.14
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
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let isDarkMode = traitCollection.userInterfaceStyle == .dark
        let palette = AngelHaloPalette.resolve(
            themeAccent: themeAccentProvider?(),
            isDarkMode: isDarkMode,
            overBrightContent: overBrightContent,
            hasNewlyLiveRooms: physics.hasNewlyLiveRooms
        )

        // 精修版 1A「丝带旋星」（温润柔珠星 + 优雅 0.70s + 纯净无涟漪）独立渲染路径
        if physics.phase == .completing {
            drawRibbonSpiralStarCompletion(in: ctx, palette: palette, isDarkMode: isDarkMode)
            return
        }

        let alpha = CGFloat(physics.overallAlpha(reduceMotion: reduceMotion))
        guard alpha > 0.005 || !particles.isEmpty else { return }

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
        // 3D 透视短轴：pitch 0° 为竖立微光环（半径约 10.5pt），翻平至 73.5° 约为 8.2pt 椭圆。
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

        // 3c. 点燃/悬停刷新态：丝绸流光带绕环公转（1.15s/圈）+ 过前沿四角星芒
        if (physics.phase == .refreshing || physics.phase == .armed) && !reduceMotion {
            drawSilkOrbitRibbon(in: ctx, rx: rx, ry: ry, palette: palette, alpha: alpha)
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
        let eased = 1.0 - pow(1.0 - progress, 2.4)
        let expand: CGFloat = 1.0 + eased * 1.45
        let waveAlpha = max(0, (1.0 - eased) * 0.95)
        let rect = CGRect(x: -rx * expand, y: -ry * expand, width: rx * expand * 2, height: ry * expand * 2)

        // 外层珊瑚金冲击光环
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

        // 内层白金锐利波锋
        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(waveAlpha))).cgColor)
        ctx.setLineWidth(max(0.7, 1.6 * (1.0 - eased)))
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
            ringRevealAlpha = alpha * max(0.18, pow(local, 1.4))
        } else {
            ringRevealAlpha = alpha
        }

        // 0. 首页亮图上的极柔护眼羽化晕（零硬边圆盘，仅柔化底图干扰，确保圣金光环清晰浮起）
        if overBrightContent {
            ctx.saveGState()
            let vignetteColors = [
                UIColor.black.withAlphaComponent(0.28 * ringRevealAlpha).cgColor,
                UIColor.black.withAlphaComponent(0.12 * ringRevealAlpha).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            if let radial = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: vignetteColors,
                locations: [0.0, 0.52, 1.0]
            ) {
                ctx.scaleBy(x: 1.45, y: 0.85)
                ctx.drawRadialGradient(
                    radial,
                    startCenter: .zero,
                    startRadius: 0,
                    endCenter: .zero,
                    endRadius: rx * 1.42,
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // 1. 浅色/亮图上的克制高对比底影，确保光环轮廓干净通透不发虚。
        ctx.saveGState()
        let shadowColor = UIColor.black.withAlphaComponent(CGFloat(palette.contrastShadowOpacity) * ringRevealAlpha * (isDarkMode ? 0.40 : 0.30))
        ctx.setStrokeColor(shadowColor.cgColor)
        ctx.setLineWidth(isDarkMode ? 6.0 : 5.4)
        ctx.strokeEllipse(in: ellipseRect.offsetBy(dx: 0, dy: 0.9))
        ctx.restoreGState()

        // 2. 双层圣光羽化外晕（深色柔和外溢，浅色收紧但保持饱和珊瑚金光感）
        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.outer.withAlpha(palette.glowOpacity * 0.58 * Double(ringRevealAlpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 7.2 : 5.4)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 14.0 : 6.5,
            color: uiColor(palette.outer.withAlpha(palette.glowOpacity * Double(ringRevealAlpha))).cgColor
        )
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(uiColor(palette.outer.withAlpha(palette.glowOpacity * 0.92 * Double(ringRevealAlpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 4.6 : 4.0)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 6.5 : 3.2,
            color: uiColor(palette.mid.withAlpha(palette.glowOpacity * 0.85 * Double(ringRevealAlpha))).cgColor
        )
        ctx.strokeEllipse(in: ellipseRect)
        ctx.restoreGState()

        // 3. 分前后半环绘制：后弧微细微暖（景深退后）、前弧饱满明亮（3D 近景立体感）
        let backArc = ellipseArcPath(rx: rx, ry: ry, startAngle: .pi, endAngle: .pi * 2)
        let frontArc = ellipseArcPath(rx: rx, ry: ry, startAngle: 0, endAngle: .pi)

        // 后弧：香槟金中层 + 柔白金芯
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.addPath(backArc)
        ctx.setStrokeColor(uiColor(palette.mid.withAlpha(Double(ringRevealAlpha) * 0.82)).cgColor)
        ctx.setLineWidth(isDarkMode ? 2.6 : 2.7)
        ctx.strokePath()
        ctx.addPath(backArc)
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(ringRevealAlpha) * 0.72)).cgColor)
        ctx.setLineWidth(isDarkMode ? 1.15 : 1.05)
        ctx.strokePath()
        ctx.restoreGState()

        // 前弧：饱满立体香槟金 + 锐利暖白金亮核
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.addPath(frontArc)
        ctx.setStrokeColor(uiColor(palette.mid.withAlpha(Double(ringRevealAlpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 3.5 : 3.4)
        ctx.setShadow(
            offset: .zero,
            blur: isDarkMode ? 4.5 : 2.2,
            color: uiColor(palette.core.withAlpha(Double(ringRevealAlpha) * 0.75)).cgColor
        )
        ctx.strokePath()
        ctx.addPath(frontArc)
        ctx.setStrokeColor(uiColor(palette.core.withAlpha(Double(ringRevealAlpha))).cgColor)
        ctx.setLineWidth(isDarkMode ? 1.85 : 1.55)
        ctx.strokePath()
        ctx.restoreGState()

        // 浅色模式金属细高光描边（前弧外沿增强通透金属质感）
        if !isDarkMode {
            ctx.saveGState()
            ctx.addPath(frontArc)
            ctx.setStrokeColor(uiColor(palette.metallicRim.withAlpha(Double(ringRevealAlpha) * 0.55)).cgColor)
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

    private func drawSilkOrbitRibbon(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        alpha: CGFloat
    ) {
        let headAngle = CGFloat(physics.orbitPhase * 2.0 * .pi)
        let segments = 22
        let arcSpan: CGFloat = 1.95 // ~112° 丝绸高光流光彗尾

        ctx.saveGState()
        ctx.setLineCap(.round)
        for i in 0..<segments {
            let t0 = CGFloat(i) / CGFloat(segments)
            let t1 = CGFloat(i + 1) / CGFloat(segments)
            let a0 = headAngle - arcSpan * (1.0 - t0)
            let a1 = headAngle - arcSpan * (1.0 - t1)

            let p0 = CGPoint(x: cos(a0) * rx, y: sin(a0) * ry)
            let p1 = CGPoint(x: cos(a1) * rx, y: sin(a1) * ry)
            let depthFactor = 0.70 + 0.30 * max(0, sin(a1)) // 前沿更亮更实
            let segAlpha = Double(alpha * pow(t1, 1.65) * depthFactor)

            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let color = palette.mid.blending(with: palette.core, amount: Double(t1)).withAlpha(segAlpha)
            ctx.setStrokeColor(uiColor(color).cgColor)
            ctx.setLineWidth(1.2 + 2.6 * t1 * depthFactor)
            if t1 > 0.65 {
                ctx.setShadow(
                    offset: .zero,
                    blur: 6.0 * t1,
                    color: uiColor(palette.core.withAlpha(segAlpha * 0.9)).cgColor
                )
            } else {
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 丝绸流光头（全周期带高亮星核，过前沿时绽放明亮四角星芒）
        let frontStrength = max(0, sin(headAngle))
        let headPoint = CGPoint(x: cos(headAngle) * rx, y: sin(headAngle) * ry)
        let flareRadius = 4.2 + 5.2 * frontStrength
        drawFourPointStar(
            in: ctx,
            at: headPoint,
            radius: flareRadius,
            color: palette.core.withAlpha(Double(alpha * (0.65 + 0.35 * frontStrength))),
            glowColor: palette.outer.withAlpha(Double(alpha * (0.45 + 0.55 * frontStrength)))
        )
    }

    /// 精修版 1A「丝带旋星」完成动效：温润柔珠星（pearl）+ 优雅 0.70s + 纯净无涟漪。
    private func drawRibbonSpiralStarCompletion(
        in ctx: CGContext,
        palette: AngelHaloPalette,
        isDarkMode: Bool
    ) {
        let snap = physics.completionSnapshot(reduceMotion: reduceMotion)
        let center = CGPoint(x: bounds.midX, y: bounds.midY + CGFloat(snap.bobY))

        // 减弱动态效果：克制温和淡出原光环，不播放旋缩与星尘。
        if reduceMotion {
            let alpha = CGFloat(snap.ringAlpha)
            guard alpha > 0.005 else { return }
            let rx = (Self.haloSize.width * 0.5) * CGFloat(snap.ringScale)
            let ry = rx * CGFloat(snap.ringAspect)
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(snap.ringTiltDegrees * .pi / 180.0))
            drawHaloRing(in: ctx, rx: rx, ry: ry, palette: palette, isDarkMode: isDarkMode, alpha: alpha)
            ctx.restoreGState()
            return
        }

        // 新开播彩蛋色板：翡翠绿金（普通刷新维持圣金珊瑚 / 浅色高对比金属珊瑚金）
        let finaleOuter = palette.usesDualToneCompletion ? palette.sparkleSecondary : palette.outer
        let finaleMid = palette.usesDualToneCompletion
            ? palette.sparkleSecondary.blending(with: palette.core, amount: isDarkMode ? 0.35 : 0.22)
            : palette.mid
        let finaleCore = palette.usesDualToneCompletion
            ? palette.core.blending(with: palette.sparkleSecondary, amount: 0.16)
            : palette.core

        // 0. 悬停环境星尘在 p = 0.00..0.30 柔和淡出
        if !particles.isEmpty && snap.ambientParticleAlpha > 0.01 {
            drawParticles(
                in: ctx,
                origin: center,
                palette: palette,
                globalAlpha: CGFloat(snap.ambientParticleAlpha)
            )
        }

        // ① 原光环柔缩抬圆交棒（p = 0.00..0.44）+ 原悬停彗星交棒（p = 0.06..0.16）
        if snap.ringAlpha > 0.005 {
            let rx = (Self.haloSize.width * 0.5) * CGFloat(snap.ringScale)
            let ry = max(2.2, rx * CGFloat(snap.ringAspect))
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: CGFloat(snap.ringTiltDegrees * .pi / 180.0))
            drawHaloRing(
                in: ctx,
                rx: rx,
                ry: ry,
                palette: palette,
                isDarkMode: isDarkMode,
                alpha: CGFloat(snap.ringAlpha)
            )
            if snap.hoverCometAlpha > 0.01 {
                drawSilkOrbitRibbon(
                    in: ctx,
                    rx: rx,
                    ry: ry,
                    palette: palette,
                    alpha: CGFloat(snap.hoverCometAlpha * snap.ringAlpha)
                )
            }
            ctx.restoreGState()
        }

        // ② 真正的内旋流光丝带（p = 0.06..0.58，26 段渐变线宽/透明，螺旋转角 2.35π）
        if snap.ribbonAlpha > 0.005 && snap.ribbonHeadU > 0.002 {
            drawInwardSpiralRibbon(
                in: ctx,
                center: center,
                snapshot: snap,
                outer: finaleOuter,
                mid: finaleMid,
                core: finaleCore,
                isDarkMode: isDarkMode
            )
        }

        // ③ 落心“叮”闪 + 温润柔珠星（pearl，peakRay = 12.2pt，保持竖直端正零晃动，无 45° 斜微芒，纯净无涟漪）
        if snap.starAlpha > 0.005 && snap.starRayLength > 0.1 {
            let starCenter = CGPoint(x: center.x, y: center.y + CGFloat(snap.starFloatY))
            drawWarmPearlStar(
                in: ctx,
                center: starCenter,
                snapshot: snap,
                outer: finaleOuter,
                mid: finaleMid,
                core: finaleCore,
                metallicRim: palette.metallicRim,
                isDarkMode: isDarkMode
            )
        }

        // ④ 5 颗轻盈上升细星尘（p = 0.46..0.98 精确起止于时间轴，终点彻底归零）
        if snap.progress >= 0.46 && snap.progress <= 0.99 {
            drawCompletionRisingMotes(
                in: ctx,
                center: center,
                progress: snap.progress,
                outer: finaleOuter,
                mid: finaleMid,
                core: finaleCore,
                isDarkMode: isDarkMode
            )
        }
    }

    private func drawInwardSpiralRibbon(
        in ctx: CGContext,
        center: CGPoint,
        snapshot snap: AngelHaloCompletionSnapshot,
        outer: AngelHaloColorRGBA,
        mid: AngelHaloColorRGBA,
        core: AngelHaloColorRGBA,
        isDarkMode: Bool
    ) {
        let segments = 26
        let headU = snap.ribbonHeadU
        let tailCompress = AngelHaloCompletionSnapshot.smoothstep(0.36, 0.56, snap.progress)
        let ribbonSpan = 0.46 * (1.0 - 0.34 * tailCompress)
        let tailU = max(0.0, headU - ribbonSpan)
        let startOrbit = physics.completionStartOrbitRadians
        let startTilt = physics.completionStartTiltDegrees

        ctx.saveGState()
        ctx.setLineCap(.round)

        // 先绘外层珊瑚金/翡翠金柔光丝带，再绘核心亮白金细丝
        for i in 0..<segments {
            let f0 = Double(i) / Double(segments)
            let f1 = Double(i + 1) / Double(segments)
            let s0 = tailU + (headU - tailU) * f0
            let s1 = tailU + (headU - tailU) * f1
            guard s1 > s0 else { continue }

            let pt0 = AngelHaloCompletionSnapshot.spiralPoint(
                s: s0,
                startOrbitRadians: startOrbit,
                startTiltDegrees: startTilt
            )
            let pt1 = AngelHaloCompletionSnapshot.spiralPoint(
                s: s1,
                startOrbitRadians: startOrbit,
                startTiltDegrees: startTilt
            )
            let p0 = CGPoint(x: center.x + CGFloat(pt0.x), y: center.y + CGFloat(pt0.y))
            let p1 = CGPoint(x: center.x + CGFloat(pt1.x), y: center.y + CGFloat(pt1.y))

            let taper = pow(f1, 1.45)
            let segAlpha = snap.ribbonAlpha * taper

            // 浅色底增加细腻高对比深暖金外鞘，避免白底发虚
            if !isDarkMode {
                ctx.beginPath()
                ctx.move(to: p0)
                ctx.addLine(to: p1)
                ctx.setStrokeColor(uiColor(outer.withAlpha(segAlpha * 0.48)).cgColor)
                ctx.setLineWidth(CGFloat(1.6 + 3.4 * taper))
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.strokePath()
            }

            // 外层珊瑚金光晕丝带
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            let outerColor = outer.blending(with: mid, amount: f1 * 0.55).withAlpha(segAlpha * (isDarkMode ? 0.92 : 0.88))
            ctx.setStrokeColor(uiColor(outerColor).cgColor)
            ctx.setLineWidth(CGFloat(1.1 + 2.8 * taper))
            if f1 > 0.55 {
                ctx.setShadow(
                    offset: .zero,
                    blur: CGFloat((isDarkMode ? 7.0 : 3.5) * f1),
                    color: uiColor(outer.withAlpha(segAlpha * (isDarkMode ? 0.85 : 0.50))).cgColor
                )
            } else {
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            ctx.strokePath()

            // 内核亮白金细丝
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

        // 丝带头部光珠星芒（p = 0.46..0.54 无缝融进主星核）
        if snap.ribbonHeadBeadAlpha > 0.01 {
            let headPt = AngelHaloCompletionSnapshot.spiralPoint(
                s: headU,
                startOrbitRadians: startOrbit,
                startTiltDegrees: startTilt
            )
            let point = CGPoint(x: center.x + CGFloat(headPt.x), y: center.y + CGFloat(headPt.y))
            let beadAlpha = snap.ribbonHeadBeadAlpha
            let beadR: CGFloat = 3.2 + CGFloat(headU) * 1.4

            ctx.saveGState()
            let rect = CGRect(x: point.x - beadR, y: point.y - beadR, width: beadR * 2, height: beadR * 2)
            ctx.setFillColor(uiColor(core.withAlpha(beadAlpha)).cgColor)
            ctx.setShadow(
                offset: .zero,
                blur: isDarkMode ? 7.0 : 4.0,
                color: uiColor(outer.withAlpha(beadAlpha * (isDarkMode ? 0.9 : 0.65))).cgColor
            )
            ctx.fillEllipse(in: rect)
            ctx.restoreGState()

            drawFourPointStar(
                in: ctx,
                at: point,
                radius: 4.8 + CGFloat(headU) * 1.8,
                color: core.withAlpha(beadAlpha * 0.95),
                glowColor: outer.withAlpha(beadAlpha * 0.75)
            )
        }
    }

    /// 温润柔珠星（pearl）：
    /// - peakRay = 12.2pt, rx = rayLen * 0.94, ry = rayLen, pinch = max(1.4, rayLen * 0.17)
    /// - 外层柔晕 auraR = rayLen * 2.15 + 6 + flash * 8
    /// - 中心柔珠核 coreR = 3.2 * (0.7 + 0.3 * min(1, rayLen / 10)) + flash * 2.6
    /// - 端正竖直零晃动，无 45° 斜微芒，纯净无涟漪
    private func drawWarmPearlStar(
        in ctx: CGContext,
        center: CGPoint,
        snapshot snap: AngelHaloCompletionSnapshot,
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
        let alpha = snap.starAlpha
        let flash = snap.dingFlash

        // 0. 首页亮图上的极柔护眼羽化，让柔珠星清晰浮起而不现圆盘边界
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

        // 1. 外层温润柔晕（深色饱满圣金珊瑚晕，浅色收紧泛白并凸显暖金轮廓）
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

        // 2. 温润凹弧四芒星路径（平滑凹弧，不生硬、不加 45° 斜微芒）
        let starPath = pearlFourPointStarPath(center: center, rx: rx, ry: ry, pinch: pinch)

        // 浅色白底：高对比金属珊瑚金外鞘，避免泛白发虚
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

        // 主星本体：温润珊瑚金外光 + 暖白金柔光填充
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

        // 温润内高光星芯（略小一号白金柔芒，增强玉润立体感）
        let innerPath = pearlFourPointStarPath(center: center, rx: rx * 0.66, ry: ry * 0.66, pinch: pinch * 0.78)
        ctx.saveGState()
        ctx.addPath(innerPath)
        ctx.setFillColor(uiColor(core.withAlpha(alpha * (0.88 + 0.12 * flash))).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // 3. 中心柔珠核（coreR = 3.2 * (0.7 + 0.3 * min(1, rayLen / 10)) + flash * 2.6）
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
        // 温润凹弧四芒：用二次贝塞尔控制点 (pinch, pinch) 生成柔和流畅的珍珠星芒轮廓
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

    /// 5 颗轻盈有机上升细星尘（p = 0.46..0.98 确定性轨迹，延续天使光环垂直上升星尘语言，绝不做四周烟花炸点）
    private func drawCompletionRisingMotes(
        in ctx: CGContext,
        center: CGPoint,
        progress p: Double,
        outer: AngelHaloColorRGBA,
        mid: AngelHaloColorRGBA,
        core: AngelHaloColorRGBA,
        isDarkMode: Bool
    ) {
        // (初始 x 偏移, 初始 y 偏移, 起始 p, 结束 p, 上升高度, 水平微飘, 半径)
        let specs: [(Double, Double, Double, Double, Double, Double, Double)] = [
            (-14.5,  2.0, 0.46, 0.94, 24.0, -1.6, 1.55),
            ( -6.8, -1.5, 0.48, 0.96, 30.0,  1.1, 1.95),
            (  1.2, -3.0, 0.47, 0.98, 34.0, -0.8, 1.70),
            (  8.4, -0.8, 0.50, 0.97, 27.0,  1.4, 2.05),
            ( 15.2,  2.5, 0.52, 0.95, 22.0, -1.2, 1.45)
        ]

        for spec in specs {
            let (x0, y0, t0, t1, rise, drift, radius) = spec
            guard p >= t0 && p <= t1 else { continue }
            let local = (p - t0) / max(0.01, t1 - t0)
            let easeRise = 1.0 - pow(1.0 - local, 2.2)
            let fadeIn = AngelHaloCompletionSnapshot.smoothstep(0.0, 0.16, local)
            let fadeOut = 1.0 - AngelHaloCompletionSnapshot.smoothstep(0.55, 1.0, local)
            let moteAlpha = fadeIn * fadeOut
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
                // 较亮星尘带精致四角微芒，肉眼与录屏清晰可见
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
