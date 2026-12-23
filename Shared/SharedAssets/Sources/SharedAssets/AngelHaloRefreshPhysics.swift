import Foundation

/// 3D Angel Halo v4 下拉刷新的物理阶段。
public enum AngelHaloPhase: Equatable, Sendable {
    /// 死区内或静止状态（pullDistance <= 10pt）。
    case idle
    /// 聚星成环（p ∈ (0, 0.42)）：4 颗微星向内旋聚合成竖立微光环。
    case gathering
    /// 3D 翻平降临（p ∈ [0.42, 1.0)）：竖环翻平（pitch 0° → 73.5°）并落位至 -7°。
    case tilting
    /// 圣光点燃（跨过 72pt 阈值，滞回 66pt）：等待松手或进入悬停。
    case armed
    /// 失重悬浮刷新态：-7° 悬浮、丝绸流光公转、星尘笔直上升、悬停 1.5s 后启用陀螺仪微倾。
    case refreshing
    /// 完成态横闪飞升：沿 -7° 斜面水平星芒横闪后 3D 压平上升消散。
    case completing
}

/// 三段微触感事件（带防抖，同一拉动周期不重复触发）。
public enum AngelHaloHapticEvent: Equatable, Sendable {
    /// 42% 翻平点：`.soft` intensity 0.25
    case flipThreshold
    /// 72pt 圣光点燃点：`.rigid` intensity 0.75
    case igniteThreshold
    /// 刷新完成收尾：`.soft` intensity 0.40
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

/// 3D Angel Halo v4 动态色板：支持默认「圣金珊瑚」、外观 2.0 主题色联动、浅色高对比自适应及新开播双色微芒。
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
            // 外观 2.0 自定义主题色联动：混合暖白生成内芯，保留主题主强调色做外晕。
            if isDarkMode {
                core = accent.blending(with: sacredWarmWhite, amount: 0.78)
                mid = accent.blending(with: sacredWarmWhite, amount: 0.36)
                outer = accent
                metallicRim = accent.blending(with: sacredWarmWhite, amount: 0.55)
            } else {
                // 浅色模式收紧泛白光晕，增强通透金属/饱和对比，避免白底发虚。
                let deepened = accent.blending(with: AngelHaloColorRGBA(rgb: 0x1E1B18), amount: 0.22)
                core = deepened.blending(with: sacredWarmWhite, amount: 0.52)
                mid = deepened.blending(with: sacredWarmWhite, amount: 0.14)
                outer = deepened
                metallicRim = deepened.blending(with: AngelHaloColorRGBA(rgb: 0x181410), amount: 0.30)
            }
        } else {
            // 默认珊瑚主题：「圣金珊瑚」配色
            if isDarkMode {
                core = sacredWarmWhite
                mid = sacredChampagneGold
                outer = sacredCoralGlow
                metallicRim = sacredWarmWhite.blending(with: sacredChampagneGold, amount: 0.45)
            } else {
                // 浅色模式强化香槟金/珊瑚金属质感，避免过白发虚。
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

/// 3D Angel Halo v4 纯 Swift 确定性物理与状态机。
/// 所有阈值、滞回、触感防抖、时间演进、陀螺仪门控与减少动态效果降级均可独立单元测试。
public struct AngelHaloPhysicsState: Equatable, Sendable {
    public static let deadzone: Double = 10.0
    public static let triggerThreshold: Double = 72.0
    public static let hysteresisThreshold: Double = 66.0
    public static let flipNormalizedProgress: Double = 0.42
    public static let targetPitchDegrees: Double = 73.5
    public static let restingTiltDegrees: Double = -7.0
    public static let orbitPeriodSeconds: Double = 1.15
    public static let hoverBobAmplitude: Double = 2.0
    public static let gyroActivationDelaySeconds: Double = 1.5
    public static let maxGyroTiltDegrees: Double = 4.0
    public static let shockwaveDurationSeconds: Double = 0.52
    public static let completionDurationSeconds: Double = 0.44

    public private(set) var phase: AngelHaloPhase = .idle
    public private(set) var pullDistance: Double = 0
    public private(set) var normalizedProgress: Double = 0
    public private(set) var hasCrossedFlipThreshold: Bool = false
    public private(set) var hasCrossedIgniteThreshold: Bool = false

    /// 悬停态累计时间（秒），达到 1.5s 后开启陀螺仪微倾。
    public private(set) var refreshElapsed: Double = 0
    /// 公转相位 [0, 1)，1.15s/圈。
    public private(set) var orbitPhase: Double = 0
    /// 圣光点燃冲击波进度 [0, 1]（0 表示未触发，>0 正在扩散）。
    public private(set) var shockwaveProgress: Double = 0
    /// 点燃瞬间的弹簧回弹脉冲 [0, 1] -> 衰减至 0。
    public private(set) var ignitionRecoil: Double = 0
    /// 完成态横闪飞升进度 [0, 1]。
    public private(set) var completionProgress: Double = 0
    /// 减少动态效果时的柔和呼吸相位（弧度）。
    public private(set) var breathingPhase: Double = 0
    /// 陀螺仪微倾角（度），范围 [-4°, +4°]。
    public private(set) var gyroTiltDegrees: Double = 0
    /// 本次刷新完成后是否有原本未播的主播变为正在直播。
    public private(set) var hasNewlyLiveRooms: Bool = false
    /// 是否正处于完成飞升前的收尾态（避免收尾中再次被残余回弹距离拉回 gathering）。
    private var suppressPullUntilSettled: Bool = false

    public init() {}

    /// 归一化有效拉距计算（10–72pt 映射到 [0, 1]）。
    public static func normalize(pullDistance: Double) -> Double {
        let effective = pullDistance - deadzone
        let span = triggerThreshold - deadzone
        guard span > 0 else { return 0 }
        return min(max(effective / span, 0), 1)
    }

    /// 实时更新下拉距离（由 UIScrollView.contentOffset KVO 120Hz 同步驱动）。
    @discardableResult
    public mutating func updatePull(
        distance: Double,
        isDragging: Bool,
        reduceMotion: Bool
    ) -> [AngelHaloHapticEvent] {
        let clampedDistance = max(0, distance.isFinite ? distance : 0)
        pullDistance = clampedDistance

        if phase == .refreshing || phase == .completing {
            normalizedProgress = 1.0
            return []
        }

        if suppressPullUntilSettled {
            if clampedDistance <= 2.0 {
                suppressPullUntilSettled = false
            } else {
                phase = .idle
                normalizedProgress = 0
                return []
            }
        }

        if clampedDistance <= Self.deadzone {
            phase = .idle
            normalizedProgress = 0
            hasCrossedFlipThreshold = false
            hasCrossedIgniteThreshold = false
            shockwaveProgress = 0
            ignitionRecoil = 0
            return []
        }

        let p = Self.normalize(pullDistance: clampedDistance)
        normalizedProgress = p
        var haptics: [AngelHaloHapticEvent] = []

        if hasCrossedIgniteThreshold {
            // 滞回区间：回拉至 66pt 以下才解除 armed，防止边界抖动连震。
            if clampedDistance < Self.hysteresisThreshold {
                hasCrossedIgniteThreshold = false
                phase = p >= Self.flipNormalizedProgress ? .tilting : .gathering
                if p < Self.flipNormalizedProgress - 0.04 {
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

        if p >= Self.flipNormalizedProgress {
            if !hasCrossedFlipThreshold {
                hasCrossedFlipThreshold = true
                if isDragging {
                    haptics.append(.flipThreshold)
                }
            }
            phase = .tilting
        } else {
            if p < Self.flipNormalizedProgress - 0.04 {
                hasCrossedFlipThreshold = false
            }
            phase = .gathering
        }

        return haptics
    }

    /// 进入悬停刷新态。
    public mutating func beginRefreshing(reduceMotion: Bool) {
        guard phase != .refreshing else { return }
        let wasArmed = phase == .armed || hasCrossedIgniteThreshold
        phase = .refreshing
        normalizedProgress = 1.0
        refreshElapsed = 0
        completionProgress = 0
        gyroTiltDegrees = 0
        hasNewlyLiveRooms = false
        suppressPullUntilSettled = false
        if !wasArmed && !reduceMotion {
            shockwaveProgress = 0.001
            ignitionRecoil = 0.75
        }
    }

    /// 结束刷新并播放完成态横闪飞升。
    @discardableResult
    public mutating func endRefreshing(
        hasNewlyLiveRooms: Bool = false,
        reduceMotion: Bool
    ) -> [AngelHaloHapticEvent] {
        guard phase == .refreshing || phase == .armed else {
            resetToIdle()
            return []
        }
        self.hasNewlyLiveRooms = hasNewlyLiveRooms
        gyroTiltDegrees = 0
        completionProgress = 0.001
        phase = .completing
        suppressPullUntilSettled = true
        return [.complete]
    }

    /// 强制重置回静止态（如视图卸载或取消）。
    public mutating func resetToIdle() {
        phase = .idle
        pullDistance = 0
        normalizedProgress = 0
        hasCrossedFlipThreshold = false
        hasCrossedIgniteThreshold = false
        refreshElapsed = 0
        orbitPhase = 0
        shockwaveProgress = 0
        ignitionRecoil = 0
        completionProgress = 0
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
        case .refreshing:
            refreshElapsed += dt
            if !reduceMotion {
                orbitPhase = (orbitPhase + dt / Self.orbitPeriodSeconds).truncatingRemainder(dividingBy: 1.0)
            }
        case .completing:
            let duration = reduceMotion ? 0.24 : Self.completionDurationSeconds
            completionProgress += dt / duration
            if !reduceMotion {
                orbitPhase = (orbitPhase + dt / Self.orbitPeriodSeconds).truncatingRemainder(dividingBy: 1.0)
            }
            if completionProgress >= 1.0 {
                completionProgress = 0
                phase = .idle
                normalizedProgress = 0
                hasCrossedFlipThreshold = false
                hasCrossedIgniteThreshold = false
                refreshElapsed = 0
                gyroTiltDegrees = 0
                hasNewlyLiveRooms = false
            }
        case .armed:
            if !reduceMotion {
                orbitPhase = (orbitPhase + dt / (Self.orbitPeriodSeconds * 1.45)).truncatingRemainder(dividingBy: 1.0)
            }
        case .idle, .gathering, .tilting:
            break
        }
    }

    /// 更新 30Hz 陀螺仪微倾输入（normalizedRoll ∈ [-1, 1]）。仅在悬停 ≥ 1.5s 且未开启减少动态效果时生效。
    public mutating func updateGyroTilt(normalizedRoll: Double, reduceMotion: Bool) {
        guard shouldEnableGyro(reduceMotion: reduceMotion) else {
            gyroTiltDegrees = 0
            return
        }
        let clamped = min(max(normalizedRoll.isFinite ? normalizedRoll : 0, -1), 1)
        let target = clamped * Self.maxGyroTiltDegrees
        // 低通平滑，避免手抖引起高频闪烁。
        gyroTiltDegrees += (target - gyroTiltDegrees) * 0.18
    }

    // MARK: - Derived Rendering Geometry

    /// 是否满足启动 CoreMotion 陀螺仪微倾的条件（悬停刷新 ≥ 1.5s 且非 Reduce Motion）。
    public func shouldEnableGyro(reduceMotion: Bool) -> Bool {
        !reduceMotion && phase == .refreshing && refreshElapsed >= Self.gyroActivationDelaySeconds
    }

    /// 3D 翻平俯仰角（度）：聚星期 0°（竖环），42%→100% 平滑翻平至 73.5°，完成态压平至 87°。
    public func pitchDegrees(reduceMotion: Bool) -> Double {
        if reduceMotion {
            return Self.targetPitchDegrees
        }
        switch phase {
        case .idle, .gathering:
            return 0
        case .tilting:
            let local = min(max((normalizedProgress - Self.flipNormalizedProgress) / (1.0 - Self.flipNormalizedProgress), 0), 1)
            let eased = 1.0 - pow(1.0 - local, 3.0)
            return eased * Self.targetPitchDegrees
        case .armed, .refreshing:
            return Self.targetPitchDegrees
        case .completing:
            let eased = completionProgress * completionProgress
            return Self.targetPitchDegrees + (87.5 - Self.targetPitchDegrees) * eased
        }
    }

    /// 光环倾斜角（度）：翻平后落位至 -7° 灵动斜角，悬停 1.5s 后叠加陀螺仪 ±4° 微倾。
    public func tiltDegrees(reduceMotion: Bool) -> Double {
        if reduceMotion {
            return Self.restingTiltDegrees
        }
        switch phase {
        case .idle, .gathering:
            return 0
        case .tilting:
            let local = min(max((normalizedProgress - Self.flipNormalizedProgress) / (1.0 - Self.flipNormalizedProgress), 0), 1)
            let eased = 1.0 - pow(1.0 - local, 2.4)
            return Self.restingTiltDegrees * eased
        case .armed:
            return Self.restingTiltDegrees
        case .refreshing:
            return Self.restingTiltDegrees + gyroTiltDegrees
        case .completing:
            return Self.restingTiltDegrees
        }
    }

    /// 垂直浮沉偏移（pt）：悬停刷新时 ±2pt 失重微浮；完成态轻盈上浮 14pt 消散。
    public func hoverOffsetY(reduceMotion: Bool) -> Double {
        if reduceMotion {
            return 0
        }
        switch phase {
        case .refreshing:
            return sin(refreshElapsed * 2.75) * Self.hoverBobAmplitude
        case .completing:
            let ascent = pow(completionProgress, 1.45)
            return -14.0 * ascent
        case .armed:
            // 点燃瞬间极轻上弹反馈
            return -sin(ignitionRecoil * .pi) * 2.4
        case .idle, .gathering, .tilting:
            return 0
        }
    }

    /// 整体缩放系数（含点燃微弹簧脉冲与完成飞升收束）。
    public func scaleFactor(reduceMotion: Bool) -> Double {
        if reduceMotion {
            switch phase {
            case .idle: return 0.9
            case .gathering, .tilting: return 0.9 + 0.1 * normalizedProgress
            case .armed, .refreshing: return 1.0
            case .completing: return 1.0 - 0.08 * completionProgress
            }
        }
        switch phase {
        case .idle:
            return 0.72
        case .gathering:
            let local = min(max(normalizedProgress / Self.flipNormalizedProgress, 0), 1)
            return 0.74 + 0.24 * local
        case .tilting:
            return 0.98 + 0.02 * normalizedProgress
        case .armed:
            return 1.0 + sin(ignitionRecoil * .pi) * 0.09
        case .refreshing:
            return 1.0 + sin(ignitionRecoil * .pi) * 0.06
        case .completing:
            return 1.0 + 0.08 * sin(min(completionProgress * 2.2, 1.0) * .pi) - 0.16 * completionProgress
        }
    }

    /// 整体可见透明度（支持减少动态效果柔和呼吸）。
    public func overallAlpha(reduceMotion: Bool) -> Double {
        switch phase {
        case .idle:
            return 0
        case .gathering:
            let local = min(max(normalizedProgress / Self.flipNormalizedProgress, 0), 1)
            return min(max(0.25 + 0.75 * local, 0), 1)
        case .tilting, .armed:
            return 1.0
        case .refreshing:
            if reduceMotion {
                return 0.68 + 0.32 * (0.5 + 0.5 * sin(breathingPhase))
            }
            return 1.0
        case .completing:
            if completionProgress < 0.35 {
                return 1.0
            }
            let fade = (completionProgress - 0.35) / 0.65
            return max(0, 1.0 - fade * fade)
        }
    }

    /// 完成态星尘颗数（常规 8 颗，有新开播主播时 +2 颗 = 10 颗）。
    public var completionStardustCount: Int {
        hasNewlyLiveRooms ? 10 : 8
    }

    /// 是否需要持续以 120Hz 驱动显示链。
    public var needsActiveDisplayLink: Bool {
        switch phase {
        case .refreshing, .completing, .armed:
            return true
        case .idle, .gathering, .tilting:
            return false
        }
    }
}

/// 全局下拉手势活跃状态协调器：
/// - 在慢拉场景下，系统原生 `UIRefreshControl` 可能在手指仍按在屏幕时就提前触发 `.valueChanged`；
/// - 协调器记录当前是否仍在拖拽以及手指抬起瞬间，使 `AngelHaloRefreshPacing` 在手指抬起后再计算最小悬停展示时长，
///   确保用户松手后 100% 能清晰看到光环悬停流光、星尘上升与完整横闪飞升，绝不“松手瞬间直接弹回”。
@MainActor
public final class AngelHaloDragCoordinator {
    public static let shared = AngelHaloDragCoordinator()

    private var activeDragCount = 0
    public private(set) var lastDragEndedAt: ContinuousClock.Instant?

    public var isDragging: Bool { activeDragCount > 0 }

    private init() {}

    public func beginDrag() {
        activeDragCount += 1
    }

    public func endDrag() {
        guard activeDragCount > 0 else { return }
        activeDragCount -= 1
        if activeDragCount == 0 {
            lastDragEndedAt = ContinuousClock.now
        }
    }

    public func waitUntilReleased(timeout: Duration = .seconds(4)) async {
        guard isDragging else { return }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while isDragging && clock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}

/// 统一刷新悬停与完成飞升节奏控制器：
/// - 若刷新在手指尚未松开时提前完成，先等待手指抬起，再从松手时刻起保证至少 `minimumHoverDuration`（默认 0.90s）悬停展示；
/// - 在真正收起 `UIRefreshControl` 前预留 `completionFlightDuration`（默认 0.40s）完整播放横闪飞升收尾动效。
public enum AngelHaloRefreshPacing {
    public static let defaultMinimumHoverDuration: Duration = .milliseconds(900)
    public static let defaultCompletionFlightDuration: Duration = .milliseconds(400)

    @MainActor
    public static func run(
        minimumHoverDuration: Duration = defaultMinimumHoverDuration,
        completionFlightDuration: Duration = defaultCompletionFlightDuration,
        onWillComplete: (@MainActor () -> Void)? = nil,
        operation: @escaping @MainActor () async -> Void
    ) async {
        // SwiftUI `.refreshable` 在视图状态变更（如 isRefreshing 切换或滚动偏移更新）时可能误取消外层 Task，
        // 导致请求被瞬间打断且 UIRefreshControl 立即弹回。用独立非取消 Task 承接单次刷新节奏并通过
        // `await task.value` 挂起外层 `.refreshable`，确保悬停流光与完成飞升完整播放后再收起槽位。
        let work = Task { @MainActor in
            let clock = ContinuousClock()
            let start = clock.now
            await operation()
            await AngelHaloDragCoordinator.shared.waitUntilReleased()
            let hoverStart: ContinuousClock.Instant
            if let releasedAt = AngelHaloDragCoordinator.shared.lastDragEndedAt, releasedAt > start {
                hoverStart = releasedAt
            } else {
                hoverStart = start
            }
            let elapsed = hoverStart.duration(to: clock.now)
            if elapsed < minimumHoverDuration {
                try? await Task.sleep(for: minimumHoverDuration - elapsed)
            }
            onWillComplete?()
            if completionFlightDuration > .zero {
                try? await Task.sleep(for: completionFlightDuration)
            }
        }
        await work.value
    }
}
