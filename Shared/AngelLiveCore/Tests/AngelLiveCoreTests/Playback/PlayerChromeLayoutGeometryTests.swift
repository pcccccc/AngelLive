import CoreGraphics
import Testing
@testable import AngelLiveCore

@Suite("PlayerChromeLayoutGeometry")
struct PlayerChromeLayoutGeometryTests {
    @Test("Concentric landscape insets preserve Dynamic Island and bottom safe area clearance")
    func concentricLandscapeInsetsClearDynamicIsland() {
        let resolved = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: 33,
            safeTop: 0,
            safeLeading: 59,
            safeBottom: 21,
            safeTrailing: 0,
            windowTop: 0,
            windowLeading: 59,
            windowBottom: 21,
            windowTrailing: 0,
            edgeInset: 16,
            statusBottomEdge: 20
        )

        #expect(resolved.top == 33)
        #expect(resolved.leading == 75)
        #expect(resolved.bottom == 33)
        #expect(resolved.trailing == 33)
    }

    @Test("Concentric landscape insets preserve larger bottom safe area when concentric edge is smaller")
    func concentricLandscapeInsetsRespectLargeBottomSafeArea() {
        let resolved = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: 12,
            safeTop: 0,
            safeLeading: 0,
            safeBottom: 21,
            safeTrailing: 59,
            windowTop: 0,
            windowLeading: 0,
            windowBottom: 21,
            windowTrailing: 59,
            edgeInset: 16,
            statusBottomEdge: 20
        )

        #expect(resolved.top == 12)
        #expect(resolved.leading == 16)
        #expect(resolved.bottom == 21)
        #expect(resolved.trailing == 75)
    }

    @Test("Fallback landscape insets respect status bar clearance and window safe areas")
    func fallbackLandscapeInsets() {
        let resolved = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: nil,
            safeTop: 0,
            safeLeading: 59,
            safeBottom: 21,
            safeTrailing: 0,
            windowTop: 0,
            windowLeading: 59,
            windowBottom: 21,
            windowTrailing: 0,
            edgeInset: 16,
            statusBottomEdge: 20
        )

        #expect(resolved.top == 20)
        #expect(resolved.leading == 75)
        #expect(resolved.bottom == 21)
        #expect(resolved.trailing == 16)
    }

    @Test("Vertical live presentation is disabled in expanded or landscape fullscreen layouts even when declared portrait")
    func verticalLivePresentationPolicy() {
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .portrait,
            isPortraitVideo: true,
            usesExpandedLayout: true,
            hasLandscapeLayout: false
        ))
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .portrait,
            isPortraitVideo: true,
            usesExpandedLayout: false,
            hasLandscapeLayout: true
        ))
        #expect(PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .portrait,
            isPortraitVideo: false,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .landscape,
            isPortraitVideo: true,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
        #expect(PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: nil,
            isPortraitVideo: true,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: nil,
            isPortraitVideo: false,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
    }

    @Test("Short-drama surface centers in landscape containers regardless of video aspect ratio")
    func shortDramaSurfaceAlignment() {
        #expect(PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: true,
            videoNaturalSize: CGSize(width: 1080, height: 1920)
        ))
        #expect(PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: true,
            videoNaturalSize: nil
        ))
        #expect(!PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: false,
            videoNaturalSize: CGSize(width: 1080, height: 1920)
        ))
        #expect(!PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: false,
            videoNaturalSize: nil
        ))
        #expect(PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: false,
            videoNaturalSize: CGSize(width: 1920, height: 1080)
        ))
    }

    @Test("Desktop control groups wrap into two rows in narrow portrait windows")
    func desktopControlRowWrapping() {
        // 300pt portrait window: usable width = 268pt
        #expect(PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 268,
            leadingWidth: 132,
            additionalLeadingWidth: 80,
            trailingWidth: 168,
            horizontalSpacing: 12
        ))
        // 600pt landscape window: usable width = 568pt
        #expect(!PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 568,
            leadingWidth: 132,
            additionalLeadingWidth: 144,
            trailingWidth: 202,
            horizontalSpacing: 12
        ))
        // Exact boundary fits on a single row; 1pt narrower wraps.
        #expect(!PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 400,
            leadingWidth: 150,
            additionalLeadingWidth: 50,
            trailingWidth: 188,
            horizontalSpacing: 12
        ))
        #expect(PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 399,
            leadingWidth: 150,
            additionalLeadingWidth: 50,
            trailingWidth: 188,
            horizontalSpacing: 12
        ))
    }

    @Test("Short-drama landscape episode pill label formats valid episode numbers and falls back cleanly")
    func shortDramaLandscapeEpisodeLabelFormatting() {
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 1) == "选集 · 第1集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 18) == "选集 · 第18集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 128) == "选集 · 第128集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: nil) == "选集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 0) == "选集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: -3) == "选集")
    }

    @Test("Short-drama landscape control metrics keep 14pt track-to-control visual gap with 44pt non-overlapping touch targets")
    func shortDramaLandscapeControlMetrics() {
        typealias Metrics = PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics

        #expect(Metrics.visualHeight == 38)
        #expect(Metrics.minTouchTarget == 44)
        #expect(Metrics.visibleTrackHeight == 4)
        #expect(Metrics.targetTrackToControlVisualGap == 14)
        #expect(Metrics.horizontalControlSpacing == 12)
        #expect(Metrics.episodePillHorizontalPadding == 12)
        #expect(Metrics.ratePillHorizontalPadding == 10)
        #expect(Metrics.progressBaselineOffset == 9)

        let railBottomInProgressBox = Metrics.minTouchTarget / 2 + Metrics.progressBaselineOffset + Metrics.visibleTrackHeight / 2
        let remainingBelowRail = Metrics.minTouchTarget - railBottomInProgressBox
        let topMarginAboveVisualControl = (Metrics.minTouchTarget - Metrics.visualHeight) / 2
        #expect(remainingBelowRail + topMarginAboveVisualControl == Metrics.targetTrackToControlVisualGap)

        // 16pt scrubbing thumb centered on the offset rail stays completely inside the 44pt progress hit box.
        let thumbRadius: CGFloat = 8
        let railCenterY = Metrics.minTouchTarget / 2 + Metrics.progressBaselineOffset
        #expect(railCenterY - thumbRadius >= 0)
        #expect(railCenterY + thumbRadius <= Metrics.minTouchTarget)
    }
}
