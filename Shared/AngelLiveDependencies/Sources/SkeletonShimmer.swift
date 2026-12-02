import SwiftUI

private extension EnvironmentValues {
    @Entry var hasSkeletonShimmerMask = false
}

extension View {
    /// Applies one moving highlight across the skeleton and its descendants.
    public func shimmering(
        active: Bool = true,
        duration: TimeInterval = 1.5,
        bounce: Bool = false,
        delay: TimeInterval = 0.25,
        bandSize: CGFloat = 0.3
    ) -> some View {
        modifier(SkeletonShimmer(
            active: active, duration: duration, bounce: bounce, delay: delay, bandSize: bandSize
        ))
    }
}

enum SkeletonShimmerMath {
    static func isActive(
        active: Bool, hasAncestorMask: Bool, reduceMotion: Bool, scenePhase: ScenePhase, duration: TimeInterval
    ) -> Bool {
        active && !hasAncestorMask && !reduceMotion && scenePhase == .active && duration > 0 && duration.isFinite
    }

    /// Each pass holds the band just outside an edge before sweeping to the opposite edge.
    static func bandRange(
        elapsed: TimeInterval, duration: TimeInterval, delay: TimeInterval, bounce: Bool, bandSize: CGFloat
    ) -> ClosedRange<CGFloat> {
        let width = bandSize.isFinite ? max(0, bandSize) : 0
        guard duration.isFinite, duration > 0, elapsed.isFinite else { return -width...0 }

        let pause = delay.isFinite ? max(0, delay) : 0
        let pass = pause + duration
        let cycle = bounce ? 2 * pass : pass
        let time = max(0, elapsed).truncatingRemainder(dividingBy: cycle)
        let returning = bounce && time >= pass
        let passTime = returning ? time - pass : time
        let progress = min(1, max(0, passTime - pause) / duration)
        let end = (1 + width) * CGFloat(returning ? 1 - progress : progress)
        return (end - width)...end
    }
}

private struct SkeletonShimmer: ViewModifier {
    let active: Bool
    let duration: TimeInterval
    let bounce: Bool
    let delay: TimeInterval
    let bandSize: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.hasSkeletonShimmerMask) private var hasAncestorMask

    func body(content: Content) -> some View {
        let isActive = SkeletonShimmerMath.isActive(
            active: active, hasAncestorMask: hasAncestorMask, reduceMotion: reduceMotion,
            scenePhase: scenePhase, duration: duration
        )
        if isActive {
            content
                .environment(\.hasSkeletonShimmerMask, true)
                .mask {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { timeline in
                        let band = SkeletonShimmerMath.bandRange(
                            elapsed: timeline.date.timeIntervalSinceReferenceDate,
                            duration: duration, delay: delay, bounce: bounce, bandSize: bandSize
                        )
                        let start = band.lowerBound
                        let end = band.upperBound
                        // SwiftUI mirrors gradient unit coordinates in right-to-left layouts.
                        LinearGradient(
                            colors: [.black.opacity(0.3), .black, .black.opacity(0.3)],
                            startPoint: UnitPoint(x: start, y: start),
                            endPoint: UnitPoint(x: end, y: end)
                        )
                    }
                }
        } else {
            content
        }
    }
}
