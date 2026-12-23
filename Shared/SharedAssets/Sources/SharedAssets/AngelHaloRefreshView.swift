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

    private func spawnCompletionBurst(count: Int, emeraldCount: Int) {
        let halfW = Self.haloSize.width * 0.60
        for i in 0..<count {
            let spread = (Double(i) / Double(max(1, count - 1))) * 2.0 - 1.0
            let x = CGFloat(spread * Double(halfW))
            let y = CGFloat((nextUnitRandom() - 0.5) * 6.0)
            let vx = CGFloat((nextUnitRandom() - 0.5) * 4.5)
            let vy = CGFloat(-(32.0 + nextUnitRandom() * 30.0))
            let lifetime = 0.44 + nextUnitRandom() * 0.26
            let radius = CGFloat(1.5 + nextUnitRandom() * 1.25)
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

        // 3c. 点燃/悬停刷新态：丝绸流光带绕环公转（1.15s/圈）+ 过前沿四角星芒
        if (physics.phase == .refreshing || physics.phase == .armed) && !reduceMotion {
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

    private func drawCompletionSweep(
        in ctx: CGContext,
        rx: CGFloat,
        ry: CGFloat,
        palette: AngelHaloPalette,
        progress: CGFloat
    ) {
        // 前 62% 完成一道沿 -7° 斜面扫过的明亮水平星芒横闪
        let sweepPhase = min(max(progress / 0.62, 0), 1)
        let sweepAlpha = sin(sweepPhase * .pi)
        guard sweepAlpha > 0.02 else { return }

        let xPos = (-rx * 1.35) + (rx * 2.7) * sweepPhase
        let halfBeam = rx * 1.15 * (0.70 + 0.30 * sweepAlpha)

        ctx.saveGState()
        let start = CGPoint(x: xPos - halfBeam, y: 0)
        let end = CGPoint(x: xPos + halfBeam, y: 0)

        let colors: [CGColor]
        if palette.usesDualToneCompletion {
            // 新开播彩蛋：暖金 + 翠绿双色微芒
            colors = [
                uiColor(palette.sparkleSecondary.withAlpha(0)).cgColor,
                uiColor(palette.sparkleSecondary.withAlpha(Double(sweepAlpha * 0.92))).cgColor,
                uiColor(palette.core.withAlpha(Double(sweepAlpha))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(Double(sweepAlpha * 0.92))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(0)).cgColor
            ]
        } else {
            colors = [
                uiColor(palette.sparklePrimary.withAlpha(0)).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(Double(sweepAlpha * 0.88))).cgColor,
                uiColor(palette.core.withAlpha(Double(sweepAlpha))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(Double(sweepAlpha * 0.88))).cgColor,
                uiColor(palette.sparklePrimary.withAlpha(0)).cgColor
            ]
        }

        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors as CFArray,
            locations: [0.0, 0.28, 0.50, 0.72, 1.0]
        ) {
            ctx.addRect(CGRect(x: xPos - halfBeam, y: -2.0, width: halfBeam * 2, height: 4.0))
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
            radius: 6.0 + 4.5 * sweepAlpha,
            color: starColor.withAlpha(Double(sweepAlpha)),
            glowColor: (palette.usesDualToneCompletion ? palette.sparkleSecondary : palette.outer)
                .withAlpha(Double(sweepAlpha * 0.85))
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
