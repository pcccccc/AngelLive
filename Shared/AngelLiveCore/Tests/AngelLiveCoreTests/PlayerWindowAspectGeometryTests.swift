import CoreGraphics
import Testing
@testable import AngelLiveCore

@Suite("Player window aspect geometry")
struct PlayerWindowAspectGeometryTests {
    private let macBookVisibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 875)
    private let macBookContentBounds = CGSize(width: 1440, height: 875)

    @Test("Rejects non-positive and non-finite natural sizes and clamps extreme ratios")
    func sanitizesNaturalSizes() {
        #expect(PlayerWindowAspectGeometry.sanitizedAspectRatio(from: .zero) == nil)
        #expect(PlayerWindowAspectGeometry.sanitizedAspectRatio(from: CGSize(width: -1920, height: 1080)) == nil)
        #expect(PlayerWindowAspectGeometry.sanitizedAspectRatio(from: CGSize(width: CGFloat.nan, height: 720)) == nil)
        #expect(PlayerWindowAspectGeometry.sanitizedAspectRatio(from: CGSize(width: 1920, height: CGFloat.infinity)) == nil)

        let standard = PlayerWindowAspectGeometry.sanitizedAspectRatio(from: CGSize(width: 1920, height: 1080))
        #expect(standard == CGSize(width: 1920, height: 1080))

        let ultraWide = PlayerWindowAspectGeometry.sanitizedAspectRatio(from: CGSize(width: 10000, height: 100))
        #expect(ultraWide == CGSize(width: 4.0, height: 1))

        let ultraTall = PlayerWindowAspectGeometry.sanitizedAspectRatio(from: CGSize(width: 100, height: 10000))
        #expect(ultraTall == CGSize(width: 0.25, height: 1))
    }

    @Test("Standard 16:9 stream preserves existing 1280x720 window without resizing")
    func preservesMatchingLandscapeWindow() {
        let size = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 1920, height: 1080),
            currentContentSize: CGSize(width: 1280, height: 720),
            maxContentBounds: macBookContentBounds,
            memory: .init()
        )
        #expect(size == CGSize(width: 1280, height: 720))
    }

    @Test("Portrait 9:16 stream preserves height and narrows width instead of stretching off-screen")
    func portraitStreamDoesNotStretchHeightPastScreen() {
        let size = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 1080, height: 1920),
            currentContentSize: CGSize(width: 1280, height: 720),
            maxContentBounds: macBookContentBounds,
            memory: .init()
        )
        #expect(size == CGSize(width: 405, height: 720))
        #expect(size.height <= macBookContentBounds.height)
    }

    @Test("4:3 landscape stream clamps cleanly within MacBook visible height")
    func fourByThreeClampsToVisibleHeight() {
        let size = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 1600, height: 1200),
            currentContentSize: CGSize(width: 1280, height: 720),
            maxContentBounds: macBookContentBounds,
            memory: .init()
        )
        #expect(size.height <= (macBookContentBounds.height * 0.92).rounded() + 1)
        #expect(PlayerWindowAspectGeometry.aspectRatiosMatch(size, CGSize(width: 4, height: 3)))
    }

    @Test("21:9 ultrawide stream preserves width and shortens height proportionally")
    func ultrawidePreservesWidth() {
        let size = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 2560, height: 1080),
            currentContentSize: CGSize(width: 1280, height: 720),
            maxContentBounds: macBookContentBounds,
            memory: .init()
        )
        #expect(size.width == 1280)
        #expect(size.height == 540)
    }

    @Test("Cross-orientation room switches remember user sizes per orientation")
    func crossOrientationRoundTripRestoresRememberedSizes() {
        var memory = PlayerWindowAspectGeometry.OrientationMemory()
        // User manually resized a 16:9 room to 960x540.
        let userLandscape = CGSize(width: 960, height: 540)
        memory = PlayerWindowAspectGeometry.updatedMemory(
            memory,
            recording: userLandscape,
            for: CGSize(width: 16, height: 9)
        )

        // Switch to 9:16 portrait stream: keeps 540pt height -> 304x540 (above 300pt portrait minimum).
        let portraitSize = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 9, height: 16),
            currentContentSize: userLandscape,
            maxContentBounds: macBookContentBounds,
            memory: memory
        )
        #expect(portraitSize == CGSize(width: 304, height: 540))

        // User manually grows portrait window to 450x800.
        let userPortrait = CGSize(width: 450, height: 800)
        memory = PlayerWindowAspectGeometry.updatedMemory(
            memory,
            recording: userPortrait,
            for: CGSize(width: 9, height: 16)
        )

        // Switch back to 16:9 landscape -> restores user's remembered 960x540 width.
        let restoredLandscape = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 16, height: 9),
            currentContentSize: userPortrait,
            maxContentBounds: macBookContentBounds,
            memory: memory
        )
        #expect(restoredLandscape == CGSize(width: 960, height: 540))

        // Switch back to 9:16 portrait -> restores user's remembered 450x800 height.
        let restoredPortrait = PlayerWindowAspectGeometry.fittedContentSize(
            for: CGSize(width: 9, height: 16),
            currentContentSize: restoredLandscape,
            maxContentBounds: macBookContentBounds,
            memory: memory
        )
        #expect(restoredPortrait == CGSize(width: 450, height: 800))
    }

    @Test("Minimum content sizes remain proportional to target aspect ratio")
    func proportionalMinimumSizes() {
        let minLandscape = PlayerWindowAspectGeometry.minimumContentSize(
            for: CGSize(width: 16, height: 9),
            maxContentBounds: macBookContentBounds
        )
        #expect(minLandscape == CGSize(width: 480, height: 270))

        let minPortrait = PlayerWindowAspectGeometry.minimumContentSize(
            for: CGSize(width: 9, height: 16),
            maxContentBounds: macBookContentBounds
        )
        #expect(minPortrait == CGSize(width: 300, height: 533))
    }

    @Test("Fitted window frame preserves center and clamps within visible screen bounds")
    func clampsFrameInsideVisibleScreen() {
        let nearTopRight = CGRect(x: 1000, y: 300, width: 405, height: 720)
        let expanded = PlayerWindowAspectGeometry.fittedWindowFrame(
            targetContentSize: CGSize(width: 1280, height: 720),
            currentWindowFrame: nearTopRight,
            chromeDelta: .zero,
            visibleScreenFrame: macBookVisibleFrame
        )
        #expect(expanded.width == 1280)
        #expect(expanded.height == 720)
        #expect(expanded.minX >= macBookVisibleFrame.minX)
        #expect(expanded.maxX <= macBookVisibleFrame.maxX)
        #expect(expanded.minY >= macBookVisibleFrame.minY)
        #expect(expanded.maxY <= macBookVisibleFrame.maxY)
    }
}
