import Foundation

/// 3D Angel Halo v5 下拉刷新的物理阶段。
public enum AngelHaloPhase: Equatable, Sendable {
    /// 死区内或静止状态（travel <= 6pt）。
    case idle
    /// 微星织环连续下拉态（travel ∈ (6pt, 78pt)，p ∈ (0, 1)）：
    /// 0.00–0.30 微星启明 → 0.16–0.62 双翼流光织环 → 0.52–0.96 3D 倾角展开；
    /// 环绕星自 p = 0.50 丝滑浮现并 1:1 跟手旋转（115pt/圈），严禁自主偷跑。
    case pulling
    /// 圣光点燃态（travel >= 78pt，滞回 70pt）：
    /// 维持过拉弹性张力与 115pt/圈 1:1 跟手转星；只要手指未松（isDragging == true），
    /// 即使系统 UIRefreshControl 提前置 isRefreshing = true 也绝不抢跑公转。
    case armed
    /// 松手回弹落位态：网络请求可已启动，视觉 1:1 随 UIScrollView 原生弹簧从过拉位弹回 60pt 槽位；
    /// 环绕星绝不随向上回弹倒转，仅沿松手角带极轻前向余韵（0.25..1.4 rad/s 指数衰减），
    /// 落位（|travel - 60| <= 2.5pt 且 |vy| < 22pt/s，或上滑 < 56pt，或 0.48s 兜底）后无缝切入 .refreshing。
    case settling
    /// 失重悬浮刷新态：从实时 spinAngle 与 settleCoastOmega 平滑加速至 4.85 rad/s 匀速公转，
    /// 全程追踪 exposedSlot 支持上滑淡出/省电暂停、滑回无缝复现与向下过拉微加速。
    case refreshing
    /// 完成收尾态：
    /// - `.success`：收尾 1「无缝旋星 + 尾韵随收」（0.80s 总长，0.48s 起同步释放槽位随信息流温柔上浮消散）；
    /// - `.failure`：诚实克制失败淡出（0.34s 总长，0.16s 起同步轻收，不播柔珠星、不给成功震动）。
    case completing
}

/// 刷新结束结局：成功播「无缝旋星 + 尾韵随收」，失败/超时播克制减速微颤淡出。
public enum AngelHaloRefreshOutcome: Equatable, Sendable {
    case success
    case failure
}

/// 连续拉距与微星织环阶段的纯数学快照（供 120Hz 渲染视图与单元测试共用同一套公式）。
public struct AngelHaloPullSnapshot: Equatable, Sendable {
    public let p: Double
    public let overallAlpha: Double
    public let slotVisibility: Double
    public let slotScale: Double
    public let tensionScale: Double
    public let glowRadius: Double
    public let glowAlpha: Double
    public let seedStarRadius: Double
    public let seedStarAlpha: Double
    public let weaveFraction: Double
    public let tiltMix: Double
    public let rx: Double
    public let ry: Double
    public let pitchDegrees: Double
    public let tiltDegrees: Double
    public let orbitStarAppear: Double
    public let spinAngle: Double
    public let tailArcSpan: Double
    public let tailDirection: Double

    /// 综合可见透明度（下拉真零渐显 × 槽位曝光可见度）。
    public var effectiveAlpha: Double {
        overallAlpha * slotVisibility
    }
}

/// 收尾 1「无缝旋星 + 尾韵随收」（0.80s 总长，0.48s 同步释放槽位，温润柔珠星 + 纯净无涟漪）采样结果。
public struct AngelHaloCompletionSnapshot: Equatable, Sendable {
    /// 标准化时间进度 p ∈ [0, 1]（对应 0.00..0.80s）
    public let progress: Double
    /// 实际流逝秒数 t ∈ [0, 0.80]
    public let elapsedSeconds: Double
    /// 悬停上下微浮平滑归零偏移（pt）
    public let bobY: Double
    /// 悬停环境星尘淡出透明度（0.00..0.24s）
    public let ambientParticleAlpha: Double
    /// ① 原 3D 光环柔和呼气收束缩放
    public let ringScale: Double
    /// ① 原光环透视纵横比 ry/rx（0.3417 → 0.59）
    public let ringAspect: Double
    /// ① 原光环倾角（度，-7° 柔顺归正至 0°）
    public let ringTiltDegrees: Double
    /// ① 原光环本体透明度（0.04..0.30s 柔和呼气消散）
    public let ringAlpha: Double
    /// ② 正在公转的环绕星本人切入向心螺旋的进度 u ∈ [0, 1]（0.00..0.32s）
    public let spiralHeadU: Double
    /// ② 向心螺旋流光丝带可见度（首帧 1.0 与最后一帧 loading 100% 像素连续）
    public let spiralAlpha: Double
    /// ② 螺旋头部光珠融合透明度（0.26..0.34s 无缝融进主星核）
    public let spiralHeadBeadAlpha: Double
    /// ② 螺旋实时拖尾弧长（首帧严格等于 loading 快照 completeTailSnapshot）
    public let spiralTailArcSpan: Double
    /// ③ 落心“叮”闪强度（0.24..0.42s）
    public let dingFlash: Double
    /// ③ 温润柔珠星峰值星芒长度（pt，峰值 12.2pt，0.22..0.46s 完整绽放，0.48..0.80s 随收淡散）
    public let starRayLength: Double
    /// ③ 温润柔珠星透明度（0.22..0.80s，终点严格归零）
    public let starAlpha: Double
    /// ③ 温润柔珠星画布内柔和上浮位移（pt，0.48..0.80s 随收上浮）
    public let starFloatY: Double
    /// ③ 温润柔珠星外层柔晕半径（pt）
    public let starAuraRadius: Double
    /// ③ 温润柔珠星中心柔珠核半径（pt）
    public let starCoreRadius: Double
    /// ③ 温润柔珠星凹弧内收半径 pinch（pt，max(1.4, 0.17 * rayLen)）
    public let starPinch: Double
    /// ④ 纯净无涟漪模式：始终为 0
    public let rippleAlpha: Double

    public static let restingRadiusX: Double = 24.0
    public static let restingRadiusY: Double = 8.2
    public static let restingAspect: Double = restingRadiusY / restingRadiusX
    public static let liftedRingAspect: Double = 0.59
    public static let spiralEndAspect: Double = 0.874
    public static let spiralDurationSeconds: Double = 0.32
    public static let pearlPeakRay: Double = 12.2
    public static let pearlWidthRatio: Double = 0.94

    @inline(__always)
    public static func clamp01(_ x: Double) -> Double {
        min(max(x, 0), 1)
    }

    @inline(__always)
    public static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    public static func smootherstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }

    @inline(__always)
    public static func easeInOutSine(_ t: Double) -> Double {
        -(cos(.pi * clamp01(t)) - 1.0) * 0.5
    }

    @inline(__always)
    public static func easeOutQuart(_ t: Double) -> Double {
        1.0 - pow(1.0 - clamp01(t), 4.0)
    }

    /// 给定螺旋参数 u ∈ [0, 1] 与完成首帧快照（实时角度与角速度），返回向心螺旋在局部平面上的坐标与半径。
    /// 在 u = 0 处位置、切线方向与角速度 100% 匹配最后一帧 loading 轨道，实现零跳变无缝切入；
    /// 随半径收缩按角动量守恒平滑微加速，u = 1 处精准落心 (0, 0)。
    public static func spiralPoint(
        u rawU: Double,
        startAngle: Double,
        startOmega: Double,
        startTiltDegrees: Double
    ) -> (x: Double, y: Double, rx: Double, ry: Double, theta: Double) {
        let u = clamp01(rawU)
        let t = u * spiralDurationSeconds
        let radialEase = smootherstep(0.0, 1.0, u)
        // C1 连续角动量微加速：d(theta)/dt|_{t=0} == startOmega，随收缩平滑增速收心。
        let boostBase = max(abs(startOmega), AngelHaloPhysicsState.targetRefreshOmega)
        let angularAccel = (2.35 * boostBase) / spiralDurationSeconds
        let theta = startAngle + startOmega * t + 0.5 * angularAccel * t * t
        let rx = restingRadiusX * (1.0 - radialEase)
        let aspect = restingAspect + (spiralEndAspect - restingAspect) * radialEase
        let ry = rx * aspect
        let localX = cos(theta) * rx
        let localY = sin(theta) * ry
        let tiltRad = (startTiltDegrees * (1.0 - radialEase)) * .pi / 180.0
        let rotX = localX * cos(tiltRad) - localY * sin(tiltRad)
        let rotY = localX * sin(tiltRad) + localY * cos(tiltRad)
        return (rotX, rotY, rx, ry, theta)
    }

    public static func evaluate(
        progress rawP: Double,
        startBobY: Double,
        startTiltDegrees: Double,
        startTailArcSpan: Double,
        reduceMotion: Bool
    ) -> AngelHaloCompletionSnapshot {
        let p = clamp01(rawP)
        let t = p * AngelHaloPhysicsState.completionDurationSeconds

        if reduceMotion {
            let fade = 1.0 - smoothstep(0.0, 1.0, p)
            return AngelHaloCompletionSnapshot(
                progress: p,
                elapsedSeconds: p * AngelHaloPhysicsState.reduceMotionCompletionDurationSeconds,
                bobY: 0,
                ambientParticleAlpha: 0,
                ringScale: 1.0 - 0.06 * p,
                ringAspect: restingAspect,
                ringTiltDegrees: startTiltDegrees,
                ringAlpha: fade,
                spiralHeadU: 0,
                spiralAlpha: 0,
                spiralHeadBeadAlpha: 0,
                spiralTailArcSpan: 0,
                dingFlash: 0,
                starRayLength: 0,
                starAlpha: 0,
                starFloatY: 0,
                starAuraRadius: 0,
                starCoreRadius: 0,
                starPinch: 0,
                rippleAlpha: 0
            )
        }

        let bobY = startBobY * (1.0 - smoothstep(0.0, 0.16, t))
        let ambientParticleAlpha = 1.0 - smoothstep(0.0, 0.24, t)

        // ① 原 3D 光环柔和呼气收束（0.00..0.30s）
        let exhale = sin(smoothstep(0.0, 0.14, t) * .pi) * 0.045
        let peelShrink = smootherstep(0.04, 0.30, t)
        let ringScale = (1.0 + exhale) * (1.0 - 0.56 * peelShrink)
        let ringAspect = restingAspect + (liftedRingAspect - restingAspect) * peelShrink
        let ringTiltDegrees = startTiltDegrees * (1.0 - peelShrink)
        let ringAlpha = 1.0 - smoothstep(0.04, 0.30, t)

        // ② 正在公转的环绕星本人带着实时角与角速度无缝切入向心螺旋（0.00..0.32s）
        let u = clamp01(t / spiralDurationSeconds)
        let spiralAlpha = 1.0 - smoothstep(0.28, 0.36, t)
        let spiralHeadBeadAlpha = 1.0 - smoothstep(0.26, 0.34, t)
        let tailCompress = smoothstep(0.18, 0.34, t)
        let spiralTailArcSpan = max(0.24, startTailArcSpan * (1.0 - 0.55 * tailCompress))

        // ③ 落心“叮”闪 + 温润柔珠星完整绽放（0.22..0.46s）+ 尾韵随收（0.48..0.80s）
        let dingFlash = sin(smoothstep(0.24, 0.42, t) * .pi)
        let starIn = easeOutQuart(smoothstep(0.22, 0.38, t))
        let starOut = smoothstep(0.48, 0.80, t)
        let starBreathe = 1.0 + 0.05 * sin(smoothstep(0.32, 0.52, t) * .pi)
        let rayLen = pearlPeakRay * starIn * starBreathe * (1.0 - 0.38 * starOut)
        let starAlpha = smoothstep(0.22, 0.29, t) * (1.0 - starOut)
        let starFloatY = -12.0 * smootherstep(0.48, 0.80, t)
        let starAuraRadius = rayLen > 0.01 ? (rayLen * 2.15 + 6.0 + dingFlash * 8.0) : 0
        let starCoreRadius = rayLen > 0.01 ? (3.2 * (0.7 + 0.3 * min(1.0, rayLen / 10.0)) + dingFlash * 2.6) : 0
        let starPinch = rayLen > 0.01 ? max(1.4, rayLen * 0.17) : 0

        return AngelHaloCompletionSnapshot(
            progress: p,
            elapsedSeconds: t,
            bobY: bobY,
            ambientParticleAlpha: ambientParticleAlpha,
            ringScale: ringScale,
            ringAspect: ringAspect,
            ringTiltDegrees: ringTiltDegrees,
            ringAlpha: ringAlpha,
            spiralHeadU: u,
            spiralAlpha: spiralAlpha,
            spiralHeadBeadAlpha: spiralHeadBeadAlpha,
            spiralTailArcSpan: spiralTailArcSpan,
            dingFlash: dingFlash,
            starRayLength: rayLen,
            starAlpha: starAlpha,
            starFloatY: starFloatY,
            starAuraRadius: starAuraRadius,
            starCoreRadius: starCoreRadius,
            starPinch: starPinch,
            rippleAlpha: 0
        )
    }
}

/// 失败/超时结束态采样结果（0.34s 柔和减速轻颤淡出，不播柔珠星、不给成功震动）。
public struct AngelHaloFailureSnapshot: Equatable, Sendable {
    public let progress: Double
    public let elapsedSeconds: Double
    public let alpha: Double
    public let ringScale: Double
    public let tremorX: Double
    public let bobY: Double
    public let orbitAngle: Double
    public let tailArcSpan: Double

    public static func evaluate(
        progress rawP: Double,
        startAngle: Double,
        startOmega: Double,
        startTailArcSpan: Double,
        startBobY: Double,
        reduceMotion: Bool
    ) -> AngelHaloFailureSnapshot {
        let p = AngelHaloCompletionSnapshot.clamp01(rawP)
        let duration = AngelHaloPhysicsState.failureDurationSeconds
        let t = p * duration
        let alpha = 1.0 - AngelHaloCompletionSnapshot.smoothstep(0.06, 1.0, p)
        let ringScale = 1.0 - 0.10 * AngelHaloCompletionSnapshot.smootherstep(0.0, 1.0, p)
        let tremorX: Double
        if reduceMotion {
            tremorX = 0
        } else {
            let env = (1.0 - p) * (1.0 - AngelHaloCompletionSnapshot.smoothstep(0.65, 1.0, p))
            tremorX = sin(p * .pi * 4.0) * 2.2 * env
        }
        let bobY = startBobY * (1.0 - AngelHaloCompletionSnapshot.smoothstep(0.0, 0.42, p))
        // 柔和减速：omega(p) = startOmega * (1 - p)，积分得 startOmega * duration * (p - 0.5 * p^2)
        let orbitAngle = reduceMotion ? startAngle : (startAngle + startOmega * duration * (p - 0.5 * p * p))
        let tailArcSpan = max(0.18, startTailArcSpan * (1.0 - 0.72 * p))
        return AngelHaloFailureSnapshot(
            progress: p,
            elapsedSeconds: t,
            alpha: alpha,
            ringScale: ringScale,
            tremorX: tremorX,
            bobY: bobY,
            orbitAngle: orbitAngle,
            tailArcSpan: tailArcSpan
        )
    }
}

/// 三段微触感事件（带防抖，同一拉动周期不重复触发；失败/滚离时绝不播成功震动）。
public enum AngelHaloHapticEvent: Equatable, Sendable {
    /// 3D 展开临界点（p = 0.52）：`.soft` intensity 0.25
    case flipThreshold
    /// 78pt 圣光点燃点：`.rigid` intensity 0.75
    case igniteThreshold
    /// 刷新成功完成收尾（且光环当前可见）：`.soft` intensity 0.40
    case complete

    public var intensity: Double {
        switch self {
        case .flipThreshold: 0.25
        case .igniteThreshold: 0.75
        case .complete: 0.40
        }
    }
}

/// 平台无关 RGBA 颜色值（0...1），便于在 SharedAssets 与 Core 单测中精确验证色板混合。
public struct AngelHaloColorRGBA: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(max(r, 0), 1)
        self.g = min(max(g, 0), 1)
        self.b = min(max(b, 0), 1)
        self.a = min(max(a, 0), 1)
    }

    public init(rgb hex: UInt32, alpha: Double = 1.0) {
        self.init(
            r: Double((hex >> 16) & 0xFF) / 255.0,
            g: Double((hex >> 8) & 0xFF) / 255.0,
            b: Double(hex & 0xFF) / 255.0,
            a: alpha
        )
    }

    public init?(hexString: String) {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.count == 6, let value = UInt32(stripped, radix: 16) else { return nil }
        self.init(rgb: value)
    }

    public func blending(with other: AngelHaloColorRGBA, amount: Double) -> AngelHaloColorRGBA {
        let t = min(max(amount, 0), 1)
        return AngelHaloColorRGBA(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t,
            a: a + (other.a - a) * t
        )
    }

    public func withAlpha(_ alpha: Double) -> AngelHaloColorRGBA {
        AngelHaloColorRGBA(r: r, g: g, b: b, a: alpha)
    }

    /// 感知亮度（ITU-R BT.709）
    public var relativeLuminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }
}

/// 3D Angel Halo 动态色板：支持默认「圣金珊瑚」、外观 2.0 主题色联动、浅色高对比自适应及新开播双色微芒。
public struct AngelHaloPalette: Equatable, Sendable {
    public let core: AngelHaloColorRGBA
    public let mid: AngelHaloColorRGBA
    public let outer: AngelHaloColorRGBA
    public let metallicRim: AngelHaloColorRGBA
    public let glowOpacity: Double
    public let contrastShadowOpacity: Double
    public let sparklePrimary: AngelHaloColorRGBA
    public let sparkleSecondary: AngelHaloColorRGBA
    public let usesDualToneCompletion: Bool

    /// 默认圣金珊瑚三色锚点
    public static let sacredWarmWhite = AngelHaloColorRGBA(rgb: 0xFFF8E2)
    public static let sacredChampagneGold = AngelHaloColorRGBA(rgb: 0xFFC773)
    public static let sacredCoralGlow = AngelHaloColorRGBA(rgb: 0xFF7D52)
    /// 新开播业务语义翠绿微芒
    public static let newlyLiveEmerald = AngelHaloColorRGBA(rgb: 0x34D399)
    public static let newlyLiveEmeraldLightMode = AngelHaloColorRGBA(rgb: 0x10B981)

    public static func resolve(
        themeAccent: AngelHaloColorRGBA? = nil,
        isDarkMode: Bool,
        overBrightContent: Bool = false,
        hasNewlyLiveRooms: Bool = false
    ) -> AngelHaloPalette {
        let core: AngelHaloColorRGBA
        let mid: AngelHaloColorRGBA
        let outer: AngelHaloColorRGBA
        let metallicRim: AngelHaloColorRGBA

        if let accent = themeAccent {
            if isDarkMode {
                core = accent.blending(with: sacredWarmWhite, amount: 0.78)
                mid = accent.blending(with: sacredWarmWhite, amount: 0.36)
                outer = accent
                metallicRim = accent.blending(with: sacredWarmWhite, amount: 0.55)
            } else {
                let deepened = accent.blending(with: AngelHaloColorRGBA(rgb: 0x1E1B18), amount: 0.22)
                core = deepened.blending(with: sacredWarmWhite, amount: 0.52)
                mid = deepened.blending(with: sacredWarmWhite, amount: 0.14)
                outer = deepened
                metallicRim = deepened.blending(with: AngelHaloColorRGBA(rgb: 0x181410), amount: 0.30)
            }
        } else {
            if isDarkMode {
                core = sacredWarmWhite
                mid = sacredChampagneGold
                outer = sacredCoralGlow
                metallicRim = sacredWarmWhite.blending(with: sacredChampagneGold, amount: 0.45)
            } else {
                core = AngelHaloColorRGBA(rgb: 0xFFF2CC)
                mid = AngelHaloColorRGBA(rgb: 0xE59A32)
                outer = AngelHaloColorRGBA(rgb: 0xE65E35)
                metallicRim = AngelHaloColorRGBA(rgb: 0xC87320)
            }
        }

        let glowOpacity: Double = isDarkMode ? 0.88 : 0.50
        let baseShadow: Double = isDarkMode ? 0.32 : 0.48
        let contrastShadowOpacity = overBrightContent ? max(baseShadow, 0.62) : baseShadow

        let sparklePrimary = isDarkMode ? sacredWarmWhite.blending(with: mid, amount: 0.35) : mid
        let sparkleSecondary: AngelHaloColorRGBA
        if hasNewlyLiveRooms {
            sparkleSecondary = isDarkMode ? newlyLiveEmerald : newlyLiveEmeraldLightMode
        } else {
            sparkleSecondary = isDarkMode ? sacredChampagneGold : outer
        }

        return AngelHaloPalette(
            core: core,
            mid: mid,
            outer: outer,
            metallicRim: metallicRim,
            glowOpacity: glowOpacity,
            contrastShadowOpacity: contrastShadowOpacity,
            sparklePrimary: sparklePrimary,
            sparkleSecondary: sparkleSecondary,
            usesDualToneCompletion: hasNewlyLiveRooms
        )
    }
}

/// 只累计越过真实顶边后手指在窗口坐标系里的下移量。布局变化或松手会切断上一次的基准。
public struct AngelHaloPullGesture: Sendable {
    private var anchor: (translation: Double, exposure: Double, inset: Double, size: CGSize)?

    public init() {}

    public mutating func distance(tracking: Bool, translation: Double, exposure: Double,
                                  topInset: Double, size: CGSize) -> Double {
        guard tracking else {
            anchor = nil
            return 0
        }
        guard let anchor, anchor.inset == topInset, anchor.size == size, exposure > 0 else {
            anchor = (translation, max(0, exposure), topInset, size)
            return 0
        }
        // 已在回弹中的槽位不能借用触摸前的距离，滚回顶部以前的手势位移也不计入。
        return max(0, min(exposure - anchor.exposure, translation - anchor.translation))
    }
}

/// 大标题折叠会反过来缩小 inset，向上限位必须在收起前确定。
public struct AngelHaloNativeRetraction: Sendable {
    private var limit: (offsetY: CGFloat, size: CGSize, deadline: TimeInterval)?
    public var isActive: Bool { limit != nil }

    public init() {}

    public mutating func begin(restingTopInset: CGFloat, adjustedTopInset: CGFloat, offsetY: CGFloat,
                               size: CGSize, isInteracting: Bool, now: TimeInterval) {
        limit = nil
        // 仅保护在顶部停稳、刷新槽仍可见的列表。已滚走的内容保持原有阅读位置。
        guard !isInteracting, offsetY <= -adjustedTopInset + 2,
              -(offsetY + restingTopInset) >= AngelHaloPhysicsState.silentCompletionSlotThreshold else { return }
        limit = (-restingTopInset, size, now + AngelHaloPhysicsState.retractionWindow)
    }

    public mutating func correction(offsetY: CGFloat, size: CGSize, isInteracting: Bool, now: TimeInterval) -> CGFloat? {
        guard let limit else { return nil }
        guard !isInteracting, size == limit.size, now < limit.deadline else {
            self.limit = nil
            return nil
        }
        return offsetY > limit.offsetY ? limit.offsetY : nil
    }

    /// UIKit 停止滚动后才检查剩余的下拉距离。刷新槽还没撤掉、内容已经滚走时都不写偏移。
    public func remainingTarget(offsetY: CGFloat, adjustedTopInset: CGFloat, size: CGSize,
                                isInteracting: Bool, isAnimating: Bool) -> CGFloat? {
        guard let limit, size == limit.size, !isInteracting, !isAnimating,
              -adjustedTopInset >= limit.offsetY - 0.5, offsetY < limit.offsetY - 0.5 else { return nil }
        return limit.offsetY
    }
}

/// 3D Angel Halo v5 纯 Swift 确定性物理与状态机：
/// - 方案 A「微星织环（Silk Orbit Weave）」0→1 连续真零渐显；
/// - 115pt/圈 1:1 跟手转星（拉距单调正转、回推优雅倒转，`.pulling`/`.armed` 零自主公转）；
/// - `.settling` 松手先回弹落位（不倒转）再从实时角平滑加速起转（4.85 rad/s）；
/// - loading 中全程追踪 `exposedSlot`（上滑淡出/省电暂停/滑回无缝复现/过拉轻推微加速）；
/// - 收尾 1「无缝旋星 + 尾韵随收」（0.80s / 0.48s 随收）与 `.failure` 克制淡出（0.34s / 0.16s 轻收）。
public struct AngelHaloPhysicsState: Equatable, Sendable {
    /// 统一连续拉距区间 [6pt, 78pt]，滞回 70pt。
    public static let deadzone: Double = 6.0
    public static let triggerThreshold: Double = 78.0
    public static let hysteresisThreshold: Double = 70.0
    /// 3D 展开临界点 p = 0.52（对应微触感 flipThreshold）。
    public static let flipNormalizedProgress: Double = 0.52
    /// 环绕星 1:1 跟手旋转基准：travel = 46pt 起点为 π/2，每 115pt 转满 1 圈。
    public static let orbitPullStartTravel: Double = 46.0
    public static let orbitPointsPerRevolution: Double = 115.0
    public static let restingSlotHeight: Double = 60.0
    static let retractionWindow: TimeInterval = 0.65
    public static let targetPitchDegrees: Double = 73.5
    public static let restingTiltDegrees: Double = -7.0
    /// 刷新态稳态角速度（rad/s）。
    public static let targetRefreshOmega: Double = 4.85
    /// `.settling` 前向余韵角速度区间（rad/s）。
    public static let settleMinCoastOmega: Double = 0.25
    public static let settleMaxCoastOmega: Double = 1.40
    /// `.settling` 落位判据。
    public static let settleTargetTolerance: Double = 2.5
    public static let settleVelocityThreshold: Double = 22.0
    public static let settleScrolledUpCutoff: Double = 56.0
    public static let settleFallbackTimeoutSeconds: Double = 0.48
    /// 滚离顶部暂停阈值与静默完成阈值。
    public static let pauseDisplayLinkSlotThreshold: Double = 4.0
    public static let silentCompletionSlotThreshold: Double = 14.0
    /// 静止与快速拖拽时的彗尾弧长（rad）。
    public static let restingTailArcSpan: Double = 0.32
    public static let maxDragTailArcSpan: Double = 1.50
    public static let steadyRefreshTailArcSpan: Double = 1.85

    public static let hoverBobAmplitude: Double = 2.0
    public static let gyroActivationDelaySeconds: Double = 1.5
    public static let maxGyroTiltDegrees: Double = 4.0
    public static let shockwaveDurationSeconds: Double = 0.52
    /// 收尾 1「无缝旋星 + 尾韵随收」总时长（0.80s）与同步释放槽位时刻（0.48s）。
    public static let completionDurationSeconds: Double = 0.80
    public static let completionCollapseDelaySeconds: Double = 0.48
    public static let reduceMotionCompletionDurationSeconds: Double = 0.30
    /// 失败/超时结束态总时长（0.34s）与同步轻收时刻（0.16s）。
    public static let failureDurationSeconds: Double = 0.34
    public static let failureCollapseDelaySeconds: Double = 0.16

    public private(set) var phase: AngelHaloPhase = .idle
    public private(set) var pullDistance: Double = 0
    public private(set) var exposedSlot: Double = 0
    public private(set) var normalizedProgress: Double = 0
    public private(set) var hasCrossedFlipThreshold: Bool = false
    public private(set) var hasCrossedIgniteThreshold: Bool = false

    /// 连续实时环绕星角度（弧度）：pulling/armed 严格 1:1 跟随 travel，settling/refreshing 连续积分零跳变。
    public private(set) var spinAngle: Double = .pi * 0.5
    /// 当前实时角速度（rad/s）。
    public private(set) var currentOmega: Double = 0
    /// `.settling` 阶段的前向余韵角速度（rad/s），绝不为负。
    public private(set) var settleCoastOmega: Double = 0
    /// `.settling` 累计等待落位时间（秒）。
    public private(set) var settleElapsed: Double = 0
    /// loading 中向下过拉轻推叠加的柔和前向加速（rad/s），随时间衰减回 0。
    public private(set) var overpullOmegaBoost: Double = 0
    /// 拖拽平滑速度（pt/s，下拉为正，回推为负）。
    public private(set) var smoothedTravelVelocity: Double = 0
    /// 实时彗尾弧长（rad）。
    public private(set) var currentTailArcSpan: Double = AngelHaloPhysicsState.restingTailArcSpan
    /// 实时彗尾方向（+1 顺向，-1 回推倒转平滑插值）。
    public private(set) var smoothedTailDirection: Double = 1.0

    /// 悬停态累计时间（秒），达到 1.5s 后开启陀螺仪微倾。
    public private(set) var refreshElapsed: Double = 0
    /// 圣光点燃冲击波进度 [0, 1]（0 表示未触发，>0 正在扩散）。
    public private(set) var shockwaveProgress: Double = 0
    /// 点燃瞬间的轻微弹性脉冲 [0, 1] -> 衰减至 0。
    public private(set) var ignitionRecoil: Double = 0
    /// 完成/失败态进度 [0, 1]。
    public private(set) var completionProgress: Double = 0
    public private(set) var completionOutcome: AngelHaloRefreshOutcome = .success
    /// 完成首帧快照（保证 loading → completing 100% 像素与角动量连续）。
    public private(set) var completionStartAngle: Double = .pi * 0.5
    public private(set) var completionStartOmega: Double = AngelHaloPhysicsState.targetRefreshOmega
    public private(set) var completionTailSnapshot: Double = AngelHaloPhysicsState.steadyRefreshTailArcSpan
    public private(set) var completionStartBobY: Double = 0
    public private(set) var completionStartTiltDegrees: Double = -7.0
    /// 减少动态效果时的柔和呼吸相位（弧度）。
    public private(set) var breathingPhase: Double = 0
    /// 陀螺仪微倾角（度），范围 [-4°, +4°]。
    public private(set) var gyroTiltDegrees: Double = 0
    /// 本次刷新完成后是否有原本未播的主播变为正在直播。
    public private(set) var hasNewlyLiveRooms: Bool = false
    /// 完成态播完后等待列表完全归零（防止尾段回弹闪回残影）。
    public private(set) var suppressPullUntilSettled: Bool = false
    /// 是否正在首页亮图上方（用于在 `"首页"` inline 标题出现前更早隐去）。
    public var overBrightContent: Bool = false

    public init() {}

    // MARK: - Pure Math Utilities

    /// iOS 标准橡皮筋阻尼映射：`(1 - 1 / (x * c / dim + 1)) * dim`。
    public static func rubberBand(_ x: Double, dimension: Double, coefficient: Double) -> Double {
        guard x > 0, dimension > 0, coefficient > 0 else { return 0 }
        return (1.0 - (1.0 / ((x * coefficient / dimension) + 1.0))) * dimension
    }

    /// 归一化有效拉距计算（6–78pt 映射到 [0, 1]）。
    public static func normalize(pullDistance: Double) -> Double {
        let effective = pullDistance - deadzone
        let span = triggerThreshold - deadzone
        guard span > 0 else { return 0 }
        return min(max(effective / span, 0), 1)
    }

    /// 过拉弹性张力缩放（travel <= 78pt 为 1.0，超过后最高平滑延展 +7%）。
    public static func tensionScale(for travel: Double) -> Double {
        guard travel > triggerThreshold else { return 1.0 }
        let rb = rubberBand(travel - triggerThreshold, dimension: 110.0, coefficient: 0.35)
        let norm = AngelHaloCompletionSnapshot.clamp01(rb / 36.0)
        return 1.0 + norm * 0.07
    }

    /// 1:1 跟手环绕星角度（115pt/圈，travel <= 46pt 时固定在底心 π/2）。
    public static func handTrackedSpinAngle(for travel: Double) -> Double {
        let extra = max(0.0, travel - orbitPullStartTravel)
        return .pi * 0.5 + (extra / orbitPointsPerRevolution) * (2.0 * .pi)
    }

    /// 计算不含 UIRefreshControl 60pt 悬停增量的连续基准顶部 inset（感知导航栏折叠变化）：
    /// - 兼容 iOS 26/27 `.large` 大标题 + `.searchable` 场景下 `UIRefreshControl` 同时把 +60pt 计入 `safeAreaInsets.top` 与 `adjustedContentInset.top` 的行为；
    /// - 结合刷新触发瞬间记录的 `appliedRefreshInset`（通常 60pt），确保跨 `beginRefreshing()` 零 60pt 跳变且实时追踪刷新期间导航栏折叠。
    public static func baselineTopInset(
        adjustedTopInset: Double,
        safeAreaTop: Double,
        isControlRefreshing: Bool,
        nonRefreshingExtraInset: Double,
        appliedRefreshInset: Double = 0
    ) -> Double {
        guard isControlRefreshing else { return adjustedTopInset }
        let safeDerived = min(adjustedTopInset, safeAreaTop + nonRefreshingExtraInset)
        if appliedRefreshInset > 0.5 {
            return min(safeDerived, max(0, adjustedTopInset - appliedRefreshInset))
        }
        return safeDerived
    }

    /// 光环中心距顶部槽位起点（slotTop）的连续偏移：
    /// - travel ∈ [0, 60]：`travel * 0.5`（严格居中于拉开空间，随信息流同频滑出）；
    /// - travel > 60：`30 + rubberBand(travel - 60, dim: 130, c: 0.50)`（在 60pt 处 C1 连续，首页有 Banner 时可按需限幅）。
    public static func slotCenterOffsetFromTop(
        travel: Double,
        maxOverpullOffset: Double? = nil
    ) -> Double {
        let t = max(0.0, travel.isFinite ? travel : 0.0)
        if t <= restingSlotHeight {
            return t * 0.5
        }
        let rb = rubberBand(t - restingSlotHeight, dimension: 130.0, coefficient: 0.50)
        let clampedRB = maxOverpullOffset.map { min(rb, max(0, $0)) } ?? rb
        return restingSlotHeight * 0.5 + clampedRB
    }

    /// 原生收起通过独立的单向限位保护顶位，始终跳过这里的旧位回写和二次弹簧。
    public static func shouldReleaseRetractGuard(
        isDragging: Bool,
        isDecelerating: Bool,
        panVelocityY: Double,
        contentOffsetDeltaY: Double,
        usesNativeRetraction: Bool = false
    ) -> Bool {
        if usesNativeRetraction || isDragging || isDecelerating { return true }
        // 手指向上滑（浏览列表）时 panVelocityY < 0；伴随 contentOffset.y 正向增大。
        if panVelocityY < -15.0 { return true }
        if contentOffsetDeltaY > 4.0 && panVelocityY < -5.0 { return true }
        return false
    }

    // MARK: - State Machine Transitions

    /// 实时更新下拉距离（由 UIScrollView.contentOffset KVO 120Hz 同步驱动）。
    /// - Parameters:
    ///   - distance: 连续基准拉距 `contentTravel`（可 <= 0，内部按需钳制）。
    ///   - isDragging: 手指是否仍在拖拽。
    ///   - dt: 距离上次更新的时间步长（秒），用于计算平滑拖拽速度驱动彗尾长度与方向。
    ///   - reduceMotion: 是否开启减少动态效果。
    @discardableResult
    public mutating func updatePull(
        distance: Double,
        isDragging: Bool,
        dt rawDT: Double = 1.0 / 60.0,
        reduceMotion: Bool
    ) -> [AngelHaloHapticEvent] {
        // 已经开始的刷新继续跟随原生槽位。普通回弹和布局变化不能创建或维持下拉。
        if !isDragging && (phase == .idle || phase == .pulling || phase == .armed) {
            if phase != .idle { resetToIdle() }
            return []
        }
        let clampedDistance = max(0, distance.isFinite ? distance : 0)
        let previousDistance = pullDistance
        let dt = min(max(rawDT.isFinite ? rawDT : (1.0 / 60.0), 0.002), 0.1)
        let instantVelocity = (clampedDistance - previousDistance) / dt

        pullDistance = clampedDistance
        exposedSlot = clampedDistance

        // .settling / .refreshing / .completing 均不再直接 return，统一追踪 exposedSlot 与速度。
        switch phase {
        case .settling:
            updateSettling(
                travel: clampedDistance,
                verticalVelocity: instantVelocity,
                reduceMotion: reduceMotion
            )
            return []
        case .refreshing:
            updateRefreshingExposure(
                exposedSlot: clampedDistance,
                isDragging: isDragging,
                travelVelocity: instantVelocity,
                reduceMotion: reduceMotion
            )
            return []
        case .completing:
            // 完成/失败阶段保持实时 exposedSlot 供尾韵随收 smoothstep(4, 34, travel) 消散。
            return []
        case .idle, .pulling, .armed:
            break
        }

        if suppressPullUntilSettled {
            if clampedDistance <= 2.0 {
                suppressPullUntilSettled = false
            } else if isDragging && clampedDistance > Self.deadzone && instantVelocity > 20.0 {
                // 用户完成一次刷新后立刻重新主动往下拉：立即解除抑制，流畅承接新一次下拉。
                suppressPullUntilSettled = false
            } else {
                phase = .idle
                normalizedProgress = 0
                return []
            }
        }

        // 平滑拖拽速度（用于彗尾自适应伸缩与正反向切换）。
        let clampedInstantVel = min(max(instantVelocity, -1400.0), 1400.0)
        smoothedTravelVelocity += (clampedInstantVel - smoothedTravelVelocity) * 0.28

        if clampedDistance <= Self.deadzone {
            phase = .idle
            normalizedProgress = 0
            hasCrossedFlipThreshold = false
            hasCrossedIgniteThreshold = false
            shockwaveProgress = 0
            ignitionRecoil = 0
            smoothedTravelVelocity = 0
            spinAngle = Self.handTrackedSpinAngle(for: 0)
            currentTailArcSpan = Self.restingTailArcSpan
            smoothedTailDirection = 1.0
            return []
        }

        let p = Self.normalize(pullDistance: clampedDistance)
        normalizedProgress = p
        var haptics: [AngelHaloHapticEvent] = []

        // 严格 1:1 跟手旋转（115pt/圈），绝不自主偷跑。
        spinAngle = Self.handTrackedSpinAngle(for: clampedDistance)
        currentOmega = 0
        updateDragTailMetrics(velocity: smoothedTravelVelocity, dt: dt)

        if hasCrossedIgniteThreshold {
            // 滞回区间：回拉至 70pt 以下才解除 armed，防止边界抖动连震。
            if clampedDistance < Self.hysteresisThreshold {
                hasCrossedIgniteThreshold = false
                phase = .pulling
                if p < Self.flipNormalizedProgress - 0.06 {
                    hasCrossedFlipThreshold = false
                }
            } else {
                phase = .armed
            }
            return haptics
        }

        if clampedDistance >= Self.triggerThreshold {
            if !hasCrossedFlipThreshold {
                hasCrossedFlipThreshold = true
            }
            hasCrossedIgniteThreshold = true
            phase = .armed
            if !reduceMotion {
                shockwaveProgress = 0.001
                ignitionRecoil = 1.0
            }
            if isDragging {
                haptics.append(.igniteThreshold)
            }
            return haptics
        }

        phase = .pulling
        if p >= Self.flipNormalizedProgress {
            if !hasCrossedFlipThreshold {
                hasCrossedFlipThreshold = true
                if isDragging {
                    haptics.append(.flipThreshold)
                }
            }
        } else if p < Self.flipNormalizedProgress - 0.06 {
            hasCrossedFlipThreshold = false
        }

        return haptics
    }

    /// 松手后先进入 `.settling` 回弹落位态：绝不随向上回弹倒转，保留松手角与轻柔前向余韵。
    public mutating func beginSettling(
        travel: Double,
        verticalVelocity: Double = 0,
        reduceMotion: Bool
    ) {
        guard phase != .refreshing && phase != .completing else { return }
        let clampedTravel = max(0, travel.isFinite ? travel : 0)
        pullDistance = clampedTravel
        exposedSlot = clampedTravel
        normalizedProgress = 1.0
        hasCrossedIgniteThreshold = true
        suppressPullUntilSettled = false
        settleElapsed = 0

        if reduceMotion {
            beginRefreshing(reduceMotion: true)
            return
        }

        // 若已经精准位于 60pt 槽位且几乎静止，或已经上滑 < 56pt，直接无缝起转。
        if (abs(clampedTravel - Self.restingSlotHeight) <= Self.settleTargetTolerance
            && abs(verticalVelocity) < Self.settleVelocityThreshold)
            || clampedTravel < Self.settleScrolledUpCutoff {
            let initialCoast = Self.settleMinCoastOmega
            settleCoastOmega = initialCoast
            currentOmega = initialCoast
            beginRefreshing(reduceMotion: false)
            return
        }

        let positiveDragSpeed = max(0.0, smoothedTravelVelocity)
        let coast = min(
            max(Self.settleMinCoastOmega + (positiveDragSpeed / 240.0) * 1.15, Self.settleMinCoastOmega),
            Self.settleMaxCoastOmega
        )
        settleCoastOmega = coast
        currentOmega = coast
        smoothedTailDirection = 1.0
        phase = .settling
    }

    /// 在 `.settling` 期间追踪回弹位移与速度，满足落位判据后自动切换至 `.refreshing`。
    @discardableResult
    public mutating func updateSettling(
        travel: Double,
        verticalVelocity: Double,
        reduceMotion: Bool
    ) -> Bool {
        guard phase == .settling else { return false }
        let clampedTravel = max(0, travel.isFinite ? travel : 0)
        pullDistance = clampedTravel
        exposedSlot = clampedTravel

        let landedAtSlot = abs(clampedTravel - Self.restingSlotHeight) <= Self.settleTargetTolerance
            && abs(verticalVelocity) < Self.settleVelocityThreshold
        let scrolledUp = clampedTravel < Self.settleScrolledUpCutoff
        let timedOut = settleElapsed >= Self.settleFallbackTimeoutSeconds

        if landedAtSlot || scrolledUp || timedOut {
            beginRefreshing(reduceMotion: reduceMotion)
            return true
        }
        return false
    }

    /// 正式进入失重悬浮刷新态（`.refreshing`）：
    /// 完整保留当前实时 `spinAngle` 与当前角速度（从 `.settling` 承接 `settleCoastOmega`），零跳帧平滑加速至 4.85 rad/s。
    public mutating func beginRefreshing(reduceMotion: Bool) {
        guard phase != .refreshing else { return }
        let wasArmedOrSettling = phase == .armed || phase == .settling || hasCrossedIgniteThreshold
        let inheritedOmega = phase == .settling ? settleCoastOmega : max(currentOmega, Self.settleMinCoastOmega)
        phase = .refreshing
        normalizedProgress = 1.0
        refreshElapsed = 0
        completionProgress = 0
        gyroTiltDegrees = 0
        overpullOmegaBoost = 0
        hasNewlyLiveRooms = false
        suppressPullUntilSettled = false
        currentOmega = reduceMotion ? 0 : inheritedOmega
        smoothedTailDirection = 1.0
        if !wasArmedOrSettling && !reduceMotion {
            shockwaveProgress = 0.001
            ignitionRecoil = 0.75
        }
    }

    /// loading 态实时追踪 `exposedSlot`：支持上滑淡出、完全滚离省电暂停、滑回无缝复现、过拉轻推微加速。
    public mutating func updateRefreshingExposure(
        exposedSlot rawSlot: Double,
        isDragging: Bool,
        travelVelocity: Double = 0,
        reduceMotion: Bool
    ) {
        let slot = max(0, rawSlot.isFinite ? rawSlot : 0)
        exposedSlot = slot
        pullDistance = slot

        guard phase == .refreshing, !reduceMotion else { return }
        if isDragging && slot > Self.restingSlotHeight && travelVelocity > 15.0 {
            let pushFactor = min(1.0, (travelVelocity - 15.0) / 380.0)
            let targetBoost = pushFactor * 2.2
            overpullOmegaBoost = max(overpullOmegaBoost, targetBoost)
        }
    }

    /// 结束刷新并进入收尾态（支持 `.success` 0.80s「无缝旋星 + 尾韵随收」与 `.failure` 0.34s 克制淡出）。
    /// - Parameters:
    ///   - outcome: 成功或失败结局。
    ///   - hasNewlyLiveRooms: 是否有新开播主播（仅 `.success` 生效）。
    ///   - silent: 滚离顶部（`exposedSlot < 14pt`）或离屏时静默结束，跳过触感与动效。
    ///   - reduceMotion: 是否开启减少动态效果。
    @discardableResult
    public mutating func endRefreshing(
        outcome: AngelHaloRefreshOutcome = .success,
        hasNewlyLiveRooms: Bool = false,
        silent: Bool = false,
        reduceMotion: Bool
    ) -> [AngelHaloHapticEvent] {
        guard phase == .refreshing || phase == .settling || phase == .armed else {
            resetToIdle()
            return []
        }

        if silent || exposedSlot < Self.silentCompletionSlotThreshold {
            phase = .idle
            normalizedProgress = 0
            hasCrossedFlipThreshold = false
            hasCrossedIgniteThreshold = false
            refreshElapsed = 0
            settleElapsed = 0
            currentOmega = 0
            overpullOmegaBoost = 0
            gyroTiltDegrees = 0
            self.hasNewlyLiveRooms = false
            completionProgress = 0
            // 静默结束且当前已滚离顶部，不阻塞后续滑回顶部重新下拉。
            suppressPullUntilSettled = exposedSlot > 2.0
            return []
        }

        completionOutcome = outcome
        completionStartAngle = spinAngle
        completionStartOmega = max(currentOmega, Self.settleMinCoastOmega)
        completionTailSnapshot = currentTailArcSpan
        completionStartBobY = hoverOffsetY(reduceMotion: reduceMotion)
        completionStartTiltDegrees = tiltDegrees(reduceMotion: reduceMotion)
        self.hasNewlyLiveRooms = (outcome == .success) ? hasNewlyLiveRooms : false
        gyroTiltDegrees = 0
        overpullOmegaBoost = 0
        completionProgress = 0.0001
        phase = .completing
        suppressPullUntilSettled = true

        switch outcome {
        case .success:
            return [.complete]
        case .failure:
            return []
        }
    }

    /// 强制重置回静止态（如视图卸载或取消）。
    public mutating func resetToIdle() {
        phase = .idle
        pullDistance = 0
        exposedSlot = 0
        normalizedProgress = 0
        hasCrossedFlipThreshold = false
        hasCrossedIgniteThreshold = false
        spinAngle = .pi * 0.5
        currentOmega = 0
        settleCoastOmega = 0
        settleElapsed = 0
        overpullOmegaBoost = 0
        smoothedTravelVelocity = 0
        currentTailArcSpan = Self.restingTailArcSpan
        smoothedTailDirection = 1.0
        refreshElapsed = 0
        shockwaveProgress = 0
        ignitionRecoil = 0
        completionProgress = 0
        completionOutcome = .success
        completionStartAngle = .pi * 0.5
        completionStartOmega = Self.targetRefreshOmega
        completionTailSnapshot = Self.steadyRefreshTailArcSpan
        completionStartBobY = 0
        completionStartTiltDegrees = Self.restingTiltDegrees
        gyroTiltDegrees = 0
        hasNewlyLiveRooms = false
        suppressPullUntilSettled = false
    }

    /// 每帧推进时间演进（CADisplayLink 120Hz 调用，dt 单位秒）。
    public mutating func advance(dt rawDT: Double, reduceMotion: Bool) {
        let dt = min(max(rawDT.isFinite ? rawDT : 0, 0), 0.05)
        guard dt > 0 else { return }

        if reduceMotion {
            breathingPhase = (breathingPhase + dt * 2.1).truncatingRemainder(dividingBy: .pi * 2)
        }

        if shockwaveProgress > 0 && !reduceMotion {
            shockwaveProgress += dt / Self.shockwaveDurationSeconds
            if shockwaveProgress >= 1.0 {
                shockwaveProgress = 0
            }
        }

        if ignitionRecoil > 0 {
            ignitionRecoil = max(0, ignitionRecoil - dt * 4.2)
        }

        switch phase {
        case .pulling, .armed:
            // 严禁在 .pulling / .armed 期间自主偷跑公转（autonomousOmega == 0）！
            // 仅将手指停住后的残留速度平滑衰减至 0，使彗尾优雅收短至 0.32 rad 柔光点睛。
            let decay = exp(-10.0 * dt)
            smoothedTravelVelocity *= decay
            if abs(smoothedTravelVelocity) < 0.5 {
                smoothedTravelVelocity = 0
            }
            updateDragTailMetrics(velocity: smoothedTravelVelocity, dt: dt)

        case .settling:
            settleElapsed += dt
            if !reduceMotion {
                // 仅带极轻前向余韵，绝不随向上回弹倒转。
                spinAngle += settleCoastOmega * dt
                settleCoastOmega = max(Self.settleMinCoastOmega * 0.65, settleCoastOmega * exp(-3.2 * dt))
                currentOmega = settleCoastOmega
                let targetTail = Self.restingTailArcSpan + min(1.2, (currentOmega / Self.targetRefreshOmega) * 1.45)
                currentTailArcSpan += (targetTail - currentTailArcSpan) * (1.0 - exp(-9.0 * dt))
                smoothedTailDirection += (1.0 - smoothedTailDirection) * (1.0 - exp(-10.0 * dt))
            }
            if settleElapsed >= Self.settleFallbackTimeoutSeconds {
                beginRefreshing(reduceMotion: reduceMotion)
            }

        case .refreshing:
            refreshElapsed += dt
            if !reduceMotion {
                overpullOmegaBoost *= exp(-6.0 * dt)
                if overpullOmegaBoost < 0.01 { overpullOmegaBoost = 0 }
                let targetOmega = Self.targetRefreshOmega + overpullOmegaBoost
                currentOmega += (targetOmega - currentOmega) * (1.0 - exp(-7.5 * dt))
                spinAngle += currentOmega * dt
                let speedRatio = currentOmega / Self.targetRefreshOmega
                let targetTail = Self.restingTailArcSpan + min(1.75, speedRatio * (Self.steadyRefreshTailArcSpan - Self.restingTailArcSpan))
                currentTailArcSpan += (targetTail - currentTailArcSpan) * (1.0 - exp(-8.0 * dt))
                smoothedTailDirection = 1.0
            }

        case .completing:
            let duration: Double
            switch completionOutcome {
            case .success:
                duration = reduceMotion ? Self.reduceMotionCompletionDurationSeconds : Self.completionDurationSeconds
            case .failure:
                duration = Self.failureDurationSeconds
            }
            completionProgress += dt / duration
            if completionProgress >= 1.0 {
                completionProgress = 0
                phase = .idle
                normalizedProgress = 0
                hasCrossedFlipThreshold = false
                hasCrossedIgniteThreshold = false
                refreshElapsed = 0
                settleElapsed = 0
                currentOmega = 0
                overpullOmegaBoost = 0
                gyroTiltDegrees = 0
                hasNewlyLiveRooms = false
                suppressPullUntilSettled = exposedSlot > 2.0
            }

        case .idle:
            break
        }
    }

    private mutating func updateDragTailMetrics(velocity: Double, dt: Double) {
        let speed = abs(velocity)
        let targetSpan = Self.restingTailArcSpan
            + min(Self.maxDragTailArcSpan - Self.restingTailArcSpan, (speed / 360.0) * (Self.maxDragTailArcSpan - Self.restingTailArcSpan))
        let spanAlpha = 1.0 - exp(-12.0 * dt)
        currentTailArcSpan += (targetSpan - currentTailArcSpan) * spanAlpha

        let targetDir: Double
        if velocity < -8.0 {
            targetDir = -1.0
        } else if velocity > 8.0 {
            targetDir = 1.0
        } else {
            targetDir = smoothedTailDirection
        }
        let dirAlpha = 1.0 - exp(-14.0 * dt)
        smoothedTailDirection += (targetDir - smoothedTailDirection) * dirAlpha
    }

    /// 更新 30Hz 陀螺仪微倾输入（normalizedRoll ∈ [-1, 1]）。仅在悬停 ≥ 1.5s、可见且未开启减少动态效果时生效。
    public mutating func updateGyroTilt(normalizedRoll: Double, reduceMotion: Bool) {
        guard shouldEnableGyro(reduceMotion: reduceMotion) else {
            gyroTiltDegrees = 0
            return
        }
        let clamped = min(max(normalizedRoll.isFinite ? normalizedRoll : 0, -1), 1)
        let target = clamped * Self.maxGyroTiltDegrees
        gyroTiltDegrees += (target - gyroTiltDegrees) * 0.18
    }

    // MARK: - Derived Rendering Geometry

    /// 滚离顶部时是否已完全隐藏（exposedSlot <= 4pt）可暂停 120Hz DisplayLink 与 30Hz 陀螺仪。
    public var isScrolledAwayDuringRefresh: Bool {
        phase == .refreshing && exposedSlot <= Self.pauseDisplayLinkSlotThreshold
    }

    /// 槽位曝光可见度：
    /// - `.refreshing`：普通页 `smoothstep(10, 50, exposedSlot)`；首页亮图（防撞 `"首页"` 标题）`smoothstep(14, 52, exposedSlot)`；
    /// - `.completing`：尾韵随收 `smoothstep(4, 34, exposedSlot)`；
    /// - 其他阶段：`1.0`。
    public func slotVisibility() -> Double {
        switch phase {
        case .refreshing:
            if overBrightContent {
                return AngelHaloCompletionSnapshot.smoothstep(14.0, 52.0, exposedSlot)
            }
            return AngelHaloCompletionSnapshot.smoothstep(10.0, 50.0, exposedSlot)
        case .completing:
            return AngelHaloCompletionSnapshot.smoothstep(4.0, 34.0, exposedSlot)
        case .idle, .pulling, .armed, .settling:
            return 1.0
        }
    }

    /// 上滑浏览时的轻柔微缩系数（0.82 → 1.0）。
    public func slotScale() -> Double {
        switch phase {
        case .refreshing:
            return 0.82 + 0.18 * slotVisibility()
        case .idle, .pulling, .armed, .settling, .completing:
            return 1.0
        }
    }

    /// 是否满足启动 CoreMotion 陀螺仪微倾的条件（悬停刷新 ≥ 1.5s、未滚离顶部且非 Reduce Motion）。
    public func shouldEnableGyro(reduceMotion: Bool) -> Bool {
        !reduceMotion
            && phase == .refreshing
            && !isScrolledAwayDuringRefresh
            && refreshElapsed >= Self.gyroActivationDelaySeconds
    }

    /// 方案 A「微星织环」+ 3D 倾角展开统一采样快照。
    public func pullSnapshot(reduceMotion: Bool) -> AngelHaloPullSnapshot {
        let effectiveP: Double
        switch phase {
        case .idle:
            effectiveP = 0
        case .pulling:
            effectiveP = normalizedProgress
        case .armed, .settling, .refreshing, .completing:
            effectiveP = 1.0
        }

        let alpha = overallAlpha(reduceMotion: reduceMotion)
        let visibility = slotVisibility()
        let sScale = slotScale()
        let tension = (phase == .armed || phase == .pulling) ? Self.tensionScale(for: pullDistance) : 1.0
        let recoilScale = 1.0 + sin(ignitionRecoil * .pi) * (phase == .armed ? 0.05 : 0.03)
        let combinedScale = tension * recoilScale * sScale

        let tiltMix: Double = reduceMotion
            ? 1.0
            : (phase == .pulling ? AngelHaloCompletionSnapshot.smoothstep(0.52, 0.96, effectiveP) : (phase == .idle ? 0.0 : 1.0))
        let weaveFrac: Double = reduceMotion
            ? 1.0
            : (phase == .pulling ? AngelHaloCompletionSnapshot.smoothstep(0.16, 0.62, effectiveP) : (phase == .idle ? 0.0 : 1.0))

        let rx = (12.0 + 12.0 * tiltMix) * combinedScale
        let ry = (12.0 - 3.8 * tiltMix) * combinedScale
        let glowR = (10.0 + 19.0 * effectiveP) * combinedScale
        let glowAlpha = alpha * (0.28 + 0.32 * tiltMix)

        let seedR = (2.0 + 3.4 * AngelHaloCompletionSnapshot.smoothstep(0.0, 0.30, effectiveP)) * combinedScale
        let seedAlpha: Double
        if reduceMotion || phase != .pulling {
            seedAlpha = 0
        } else {
            seedAlpha = alpha * (1.0 - AngelHaloCompletionSnapshot.smoothstep(0.42, 0.68, effectiveP))
        }

        let orbitAppear: Double
        if reduceMotion || phase == .idle {
            orbitAppear = 0
        } else if phase == .pulling {
            orbitAppear = AngelHaloCompletionSnapshot.smoothstep(0.50, 0.84, effectiveP)
        } else {
            orbitAppear = 1.0
        }

        return AngelHaloPullSnapshot(
            p: effectiveP,
            overallAlpha: alpha,
            slotVisibility: visibility,
            slotScale: sScale,
            tensionScale: tension,
            glowRadius: glowR,
            glowAlpha: glowAlpha,
            seedStarRadius: seedR,
            seedStarAlpha: seedAlpha,
            weaveFraction: weaveFrac,
            tiltMix: tiltMix,
            rx: rx,
            ry: ry,
            pitchDegrees: pitchDegrees(reduceMotion: reduceMotion),
            tiltDegrees: tiltDegrees(reduceMotion: reduceMotion),
            orbitStarAppear: orbitAppear,
            spinAngle: spinAngle,
            tailArcSpan: currentTailArcSpan,
            tailDirection: smoothedTailDirection
        )
    }

    /// 3D 翻平俯仰角（度）：`0.52..0.96` 平滑展开 `0° → 73.5°`。
    public func pitchDegrees(reduceMotion: Bool) -> Double {
        if reduceMotion {
            return Self.targetPitchDegrees
        }
        switch phase {
        case .idle:
            return 0
        case .pulling:
            return Self.targetPitchDegrees * AngelHaloCompletionSnapshot.smoothstep(0.52, 0.96, normalizedProgress)
        case .armed, .settling, .refreshing:
            return Self.targetPitchDegrees
        case .completing:
            return Self.targetPitchDegrees
        }
    }

    /// 光环倾斜角（度）：`0.52..0.96` 平滑倾斜 `0° → -7°`，悬停 1.5s 后叠加陀螺仪 ±4° 微倾。
    public func tiltDegrees(reduceMotion: Bool) -> Double {
        if reduceMotion {
            return Self.restingTiltDegrees
        }
        switch phase {
        case .idle:
            return 0
        case .pulling:
            return Self.restingTiltDegrees * AngelHaloCompletionSnapshot.smoothstep(0.52, 0.96, normalizedProgress)
        case .armed, .settling:
            return Self.restingTiltDegrees
        case .refreshing:
            return Self.restingTiltDegrees + gyroTiltDegrees
        case .completing:
            return Self.restingTiltDegrees
        }
    }

    /// 当前成功完成态「无缝旋星 + 尾韵随收」连续曲线快照。
    public func completionSnapshot(reduceMotion: Bool) -> AngelHaloCompletionSnapshot {
        AngelHaloCompletionSnapshot.evaluate(
            progress: completionProgress,
            startBobY: completionStartBobY,
            startTiltDegrees: completionStartTiltDegrees,
            startTailArcSpan: completionTailSnapshot,
            reduceMotion: reduceMotion
        )
    }

    /// 当前失败结束态连续曲线快照。
    public func failureSnapshot(reduceMotion: Bool) -> AngelHaloFailureSnapshot {
        AngelHaloFailureSnapshot.evaluate(
            progress: completionProgress,
            startAngle: completionStartAngle,
            startOmega: completionStartOmega,
            startTailArcSpan: completionTailSnapshot,
            startBobY: completionStartBobY,
            reduceMotion: reduceMotion
        )
    }

    /// 垂直浮沉偏移（pt）：悬停刷新时 ±2pt 失重微浮；完成态前 0.16s 平滑归零。
    public func hoverOffsetY(reduceMotion: Bool) -> Double {
        if reduceMotion {
            return 0
        }
        switch phase {
        case .refreshing:
            return sin(refreshElapsed * 2.75) * Self.hoverBobAmplitude * slotVisibility()
        case .completing:
            switch completionOutcome {
            case .success:
                return completionSnapshot(reduceMotion: false).bobY
            case .failure:
                return failureSnapshot(reduceMotion: false).bobY
            }
        case .armed:
            return -sin(ignitionRecoil * .pi) * 1.8
        case .idle, .pulling, .settling:
            return 0
        }
    }

    /// 整体缩放系数（彻底消除旧版 0.74 硬弹，过拉启用弹性张力 1.0 → 1.07）。
    public func scaleFactor(reduceMotion: Bool) -> Double {
        if reduceMotion {
            switch phase {
            case .idle: return 1.0
            case .pulling: return 0.92 + 0.08 * normalizedProgress
            case .armed, .settling, .refreshing: return slotScale()
            case .completing: return 1.0 - 0.08 * completionProgress
            }
        }
        switch phase {
        case .idle:
            return 1.0
        case .pulling:
            return 1.0
        case .armed:
            return Self.tensionScale(for: pullDistance) * (1.0 + sin(ignitionRecoil * .pi) * 0.05)
        case .settling:
            return 1.0
        case .refreshing:
            return slotScale() * (1.0 + sin(ignitionRecoil * .pi) * 0.03)
        case .completing:
            return 1.0
        }
    }

    /// 整体可见透明度（方案 A 真零渐显 `smoothstep(0.0, 0.26, p)`，彻底移除 0→0.25 硬跳）。
    public func overallAlpha(reduceMotion: Bool) -> Double {
        switch phase {
        case .idle:
            return 0
        case .pulling:
            return AngelHaloCompletionSnapshot.smoothstep(0.0, 0.26, normalizedProgress)
        case .armed, .settling:
            return 1.0
        case .refreshing:
            let base: Double
            if reduceMotion {
                base = 0.68 + 0.32 * (0.5 + 0.5 * sin(breathingPhase))
            } else {
                base = 1.0
            }
            return base
        case .completing:
            switch completionOutcome {
            case .success:
                if reduceMotion {
                    return max(0, 1.0 - completionProgress)
                }
                let snap = completionSnapshot(reduceMotion: false)
                return max(snap.ringAlpha, max(snap.spiralAlpha, snap.starAlpha))
            case .failure:
                return failureSnapshot(reduceMotion: reduceMotion).alpha
            }
        }
    }

    /// 完成态轻盈上升星尘颗数（常规 5 颗确定性上升星尘；失败态 0 颗）。
    public var completionStardustCount: Int {
        completionOutcome == .success ? 5 : 0
    }

    /// 是否需要持续以 120Hz 驱动显示链：
    /// - 滚离顶部（`exposedSlot <= 4pt`）时自动暂停省电；
    /// - `.pulling` / `.armed` 仅在冲击波、点燃脉冲或拖拽彗尾尚在衰减回静止时短暂保持 DisplayLink。
    public var needsActiveDisplayLink: Bool {
        switch phase {
        case .settling, .completing:
            return true
        case .refreshing:
            return !isScrolledAwayDuringRefresh
        case .pulling, .armed:
            return shockwaveProgress > 0
                || ignitionRecoil > 0
                || abs(smoothedTravelVelocity) > 0.5
                || abs(currentTailArcSpan - Self.restingTailArcSpan) > 0.01
        case .idle:
            return false
        }
    }
}

/// 按 `ObjectIdentifier(scrollView)` 与单次刷新 token 隔离的下拉手势与落位状态协调器：
/// - 杜绝页面内横向 Banner（如 `HomeHeroCarousel`）或 loading 中二次拖动污染当前垂直列表的悬停计时；
/// - 精准协同 `.settling` 落位起转时刻、loading 中滚离静默判定、以及完成瞬间手指正按住屏幕的延迟归位。
@MainActor
public final class AngelHaloDragCoordinator {
    public static let shared = AngelHaloDragCoordinator()

    private struct ScrollViewRecord {
        var isDragging: Bool = false
        var touchInProgress: (@MainActor () -> Bool)?
        var lastDragEndedAt: ContinuousClock.Instant?
        var isSettling: Bool = false
        var activeToken: UInt64 = 0
        var hoverStartedAt: ContinuousClock.Instant?
        var hoverStartedToken: UInt64 = 0
        var exposedSlot: Double = 60.0
        var isActiveOnScreen: Bool = true
    }

    private var records: [ObjectIdentifier: ScrollViewRecord] = [:]
    private var nextToken: UInt64 = 1

    private init() {}

    /// pan 已经结束时 UIScrollView 可能还在跟踪触摸，且松手不一定再产生偏移通知。
    func observeTouch(for scrollViewID: ObjectIdentifier, _ isTouching: @escaping @MainActor () -> Bool) {
        records[scrollViewID, default: ScrollViewRecord()].touchInProgress = isTouching
    }

    public func beginDrag(for scrollViewID: ObjectIdentifier) {
        var rec = records[scrollViewID] ?? ScrollViewRecord()
        rec.isDragging = true
        records[scrollViewID] = rec
    }

    public func endDrag(for scrollViewID: ObjectIdentifier) {
        var rec = records[scrollViewID] ?? ScrollViewRecord()
        guard rec.isDragging else { return }
        rec.isDragging = false
        rec.lastDragEndedAt = ContinuousClock.now
        records[scrollViewID] = rec
    }

    /// 开启一次新的刷新会话 token，确保 loading 期间的二次拖动不会重置该次刷新的悬停起算点。
    @discardableResult
    public func beginRefreshSession(for scrollViewID: ObjectIdentifier) -> UInt64 {
        var rec = records[scrollViewID] ?? ScrollViewRecord()
        let token = nextToken
        nextToken &+= 1
        rec.activeToken = token
        rec.hoverStartedAt = nil
        rec.hoverStartedToken = 0
        records[scrollViewID] = rec
        return token
    }

    public func markSettling(for scrollViewID: ObjectIdentifier) {
        var rec = records[scrollViewID] ?? ScrollViewRecord()
        rec.isSettling = true
        records[scrollViewID] = rec
    }

    /// 标记 `.settling` 已正式落位起转（每个刷新 token 仅记录一次起算时刻）。
    public func markHoverStarted(for scrollViewID: ObjectIdentifier) {
        var rec = records[scrollViewID] ?? ScrollViewRecord()
        rec.isSettling = false
        if rec.activeToken == 0 {
            let token = nextToken
            nextToken &+= 1
            rec.activeToken = token
        }
        if rec.hoverStartedToken != rec.activeToken {
            rec.hoverStartedAt = ContinuousClock.now
            rec.hoverStartedToken = rec.activeToken
        }
        records[scrollViewID] = rec
    }

    public func updateExposure(
        for scrollViewID: ObjectIdentifier,
        exposedSlot: Double,
        isActiveOnScreen: Bool
    ) {
        var rec = records[scrollViewID] ?? ScrollViewRecord()
        rec.exposedSlot = max(0, exposedSlot.isFinite ? exposedSlot : 0)
        rec.isActiveOnScreen = isActiveOnScreen
        records[scrollViewID] = rec
    }

    public func unregister(scrollViewID: ObjectIdentifier) {
        records.removeValue(forKey: scrollViewID)
    }

    public func isDragging(for scrollViewID: ObjectIdentifier) -> Bool {
        guard let record = records[scrollViewID], record.isActiveOnScreen else { return false }
        return record.touchInProgress?() ?? record.isDragging
    }

    public func isSettling(for scrollViewID: ObjectIdentifier) -> Bool {
        records[scrollViewID]?.isSettling ?? false
    }

    public func lastDragEndedAt(for scrollViewID: ObjectIdentifier) -> ContinuousClock.Instant? {
        records[scrollViewID]?.lastDragEndedAt
    }

    public func hoverStartedAt(for scrollViewID: ObjectIdentifier) -> ContinuousClock.Instant? {
        records[scrollViewID]?.hoverStartedAt
    }

    public func exposedSlot(for scrollViewID: ObjectIdentifier) -> Double {
        records[scrollViewID]?.exposedSlot ?? 60.0
    }

    public func shouldCompleteSilently(for scrollViewID: ObjectIdentifier) -> Bool {
        guard let rec = records[scrollViewID] else { return false }
        return !rec.isActiveOnScreen || rec.exposedSlot < AngelHaloPhysicsState.silentCompletionSlotThreshold
    }

    public func waitUntilReleased(for scrollViewID: ObjectIdentifier, timeout: Duration? = nil) async {
        let deadline = timeout.map { ContinuousClock.now.advanced(by: $0) }
        while isDragging(for: scrollViewID) && !Task.isCancelled {
            if let deadline, ContinuousClock.now >= deadline { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    public func waitUntilSettled(
        for scrollViewID: ObjectIdentifier,
        timeout: Duration = .milliseconds(550)
    ) async {
        guard isSettling(for: scrollViewID) else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while isSettling(for: scrollViewID) && clock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

/// 统一刷新悬停与「尾韵随收」节奏控制器：
/// - 按指定 `scrollViewID` 隔离手势与落位状态，绝不受横向 Banner 或 loading 中二次拖动污染；
/// - 最小可见悬停从落位起转时刻保底计算；
/// - 成功态在 `0.48s`（温润柔珠星完整绽放后）同步释放 `UIRefreshControl` 槽位，让 `0.48..0.80s` 尾韵随信息流上浮消散；
/// - 失败态不播柔珠星，在 `0.16s` 起同步轻收（总长 `0.34s`）；
/// - 滚离顶部（`exposedSlot < 14pt`）或离屏时静默即时收起，绝不强行等待或把用户拽回顶部；
/// - 完成释放瞬间若手指正按住屏幕，暂不抢夺 `contentOffset`，待手指抬起后再顺滑归位。
public enum AngelHaloRefreshPacing {
    public static let defaultMinimumHoverDuration: Duration = .milliseconds(900)
    public static let defaultSuccessCollapseDelay: Duration = .milliseconds(480)
    public static let defaultFailureCollapseDelay: Duration = .milliseconds(160)

    @MainActor
    public static func run(
        scrollViewIDProvider: (@MainActor () -> ObjectIdentifier?)? = nil,
        minimumHoverDuration: Duration = defaultMinimumHoverDuration,
        successCollapseDelay: Duration = defaultSuccessCollapseDelay,
        failureCollapseDelay: Duration = defaultFailureCollapseDelay,
        onWillComplete: (@MainActor (AngelHaloRefreshOutcome) -> Void)? = nil,
        operation: @escaping @MainActor () async -> AngelHaloRefreshOutcome
    ) async {
        await run(
            scrollViewIDProvider: scrollViewIDProvider,
            minimumHoverDuration: minimumHoverDuration,
            successCollapseDelay: successCollapseDelay,
            failureCollapseDelay: failureCollapseDelay,
            now: { .now },
            sleep: { try? await Task.sleep(for: $0) },
            onWillComplete: onWillComplete,
            operation: operation
        )
    }

    @MainActor
    static func run(
        scrollViewIDProvider: (@MainActor () -> ObjectIdentifier?)?,
        minimumHoverDuration: Duration,
        successCollapseDelay: Duration,
        failureCollapseDelay: Duration,
        now: @escaping @MainActor () -> ContinuousClock.Instant,
        sleep: @escaping @MainActor (Duration) async -> Void,
        onWillComplete: (@MainActor (AngelHaloRefreshOutcome) -> Void)?,
        operation: @escaping @MainActor () async -> AngelHaloRefreshOutcome
    ) async {
        // 用独立非取消 Task 承接单次刷新节奏，防止 SwiftUI `.refreshable` 在布局变化时误取消外层 Task。
        let work = Task { @MainActor in
            let start = now()
            let outcome = await operation()

            let coordinator = AngelHaloDragCoordinator.shared
            let svID = scrollViewIDProvider?()

            if let svID, coordinator.isDragging(for: svID) {
                // 请求已经完成。松手直接交还原生收起，不再从松手时重新等待一轮悬停。
                await coordinator.waitUntilReleased(for: svID)
                onWillComplete?(outcome)
                return
            }
            if let svID {
                await coordinator.waitUntilSettled(for: svID)
            }

            let isSilentBeforeHover = svID.map { coordinator.shouldCompleteSilently(for: $0) } ?? false
            if !isSilentBeforeHover {
                let hoverStart: ContinuousClock.Instant
                if let svID, let landedAt = coordinator.hoverStartedAt(for: svID), landedAt >= start {
                    hoverStart = landedAt
                } else if let svID, let releasedAt = coordinator.lastDragEndedAt(for: svID), releasedAt > start {
                    hoverStart = releasedAt
                } else {
                    hoverStart = start
                }

                let elapsed = hoverStart.duration(to: now())
                if elapsed < minimumHoverDuration {
                    let targetEnd = hoverStart.advanced(by: minimumHoverDuration)
                    while now() < targetEnd {
                        if let svID, coordinator.shouldCompleteSilently(for: svID) {
                            break
                        }
                        let remaining = now().duration(to: targetEnd)
                        let step = remaining < .milliseconds(40) ? remaining : .milliseconds(40)
                        if step > .zero {
                            await sleep(step)
                        }
                    }
                }
            }

            let isSilent = svID.map { coordinator.shouldCompleteSilently(for: $0) } ?? false
            onWillComplete?(outcome)

            if !isSilent {
                let collapseDelay = (outcome == .success) ? successCollapseDelay : failureCollapseDelay
                if collapseDelay > .zero {
                    let deadline = now().advanced(by: collapseDelay)
                    while now() < deadline {
                        if let svID, !coordinator.isDragging(for: svID),
                           coordinator.exposedSlot(for: svID) < 10.0 {
                            // 用户在收尾前半段已主动完全滑离顶部：提前放行收起槽位，不卡手。
                            break
                        }
                        let remaining = now().duration(to: deadline)
                        let step = remaining < .milliseconds(25) ? remaining : .milliseconds(25)
                        if step > .zero {
                            await sleep(step)
                        }
                    }
                }
            }
            // 包含静默完成和刷新期间才附着的列表。以当前绑定为准。
            if let current = scrollViewIDProvider?() {
                await coordinator.waitUntilReleased(for: current)
            }
        }
        await work.value
    }

    /// 兼容无返回值闭包的便捷重载（默认 `.success`）。
    @MainActor
    public static func run(
        scrollViewIDProvider: (@MainActor () -> ObjectIdentifier?)? = nil,
        minimumHoverDuration: Duration = defaultMinimumHoverDuration,
        successCollapseDelay: Duration = defaultSuccessCollapseDelay,
        onWillComplete: (@MainActor () -> Void)? = nil,
        operation: @escaping @MainActor () async -> Void
    ) async {
        await run(
            scrollViewIDProvider: scrollViewIDProvider,
            minimumHoverDuration: minimumHoverDuration,
            successCollapseDelay: successCollapseDelay,
            onWillComplete: { _ in onWillComplete?() },
            operation: {
                await operation()
                return .success
            }
        )
    }
}
