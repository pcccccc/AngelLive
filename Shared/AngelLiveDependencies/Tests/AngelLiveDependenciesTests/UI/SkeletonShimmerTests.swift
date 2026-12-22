import SwiftUI
import Testing
@testable import AngelLiveDependencies

@Suite("Skeleton shimmer timing")
struct SkeletonShimmerTests {
    @Test(arguments: [
        (0.0, -0.5, 0.0),
        (0.5, -0.5, 0.0),
        (1.0, -0.5, 0.0),
        (1.5, -0.125, 0.375),
        (2.0, 0.25, 0.75),
        (2.5, 0.625, 1.125),
        (3.0, -0.5, 0.0),
        (4.0, -0.5, 0.0),
        (5.0, 0.25, 0.75),
    ])
    func forwardPassHoldsThenRepeats(_ sample: (Double, CGFloat, CGFloat)) {
        let range = SkeletonShimmerMath.bandRange(
            elapsed: sample.0, duration: 2, delay: 1, bounce: false, bandSize: 0.5
        )
        #expect(range.lowerBound == sample.1)
        #expect(range.upperBound == sample.2)
    }

    @Test(arguments: [
        (0.0, -0.5, 0.0),
        (2.0, 0.25, 0.75),
        (3.0, 1.0, 1.5),
        (3.5, 1.0, 1.5),
        (4.0, 1.0, 1.5),
        (4.5, 0.625, 1.125),
        (5.0, 0.25, 0.75),
        (5.5, -0.125, 0.375),
        (6.0, -0.5, 0.0),
        (6.5, -0.5, 0.0),
        (7.0, -0.5, 0.0),
    ])
    func bounceHoldsBothEdgesAndReturns(_ sample: (Double, CGFloat, CGFloat)) {
        let range = SkeletonShimmerMath.bandRange(
            elapsed: sample.0, duration: 2, delay: 1, bounce: true, bandSize: 0.5
        )
        #expect(range.lowerBound == sample.1)
        #expect(range.upperBound == sample.2)
    }

    @Test func negativeDelayBehavesLikeZeroDelay() {
        let negative = SkeletonShimmerMath.bandRange(
            elapsed: 0.5, duration: 2, delay: -1, bounce: false, bandSize: 0.5
        )
        #expect(negative == -0.125...0.375)
    }

    @Test func activityRequiresEveryCondition() {
        func enabled(_ active: Bool = true, _ ancestor: Bool = false, _ reduceMotion: Bool = false,
                     _ phase: ScenePhase = .active, _ duration: TimeInterval = 1) -> Bool {
            SkeletonShimmerMath.isActive(
                active: active, hasAncestorMask: ancestor, reduceMotion: reduceMotion,
                scenePhase: phase, duration: duration
            )
        }
        #expect(enabled())
        #expect(!enabled(false))
        #expect(!enabled(true, true))
        #expect(!enabled(true, false, true))
        #expect(!enabled(true, false, false, .inactive))
        #expect(!enabled(true, false, false, .background))
        #expect(!enabled(true, false, false, .active, 0))
        #expect(!enabled(true, false, false, .active, -1))
        #expect(!enabled(true, false, false, .active, .infinity))
        #expect(!enabled(true, false, false, .active, .nan))
    }
}
