import CoreGraphics
import Foundation

/// Pure layout and presentation rules shared by iOS and macOS player chrome.
public enum PlayerChromeLayoutGeometry {
    public struct ResolvedEdgeInsets: Sendable, Equatable {
        public let top: CGFloat
        public let leading: CGFloat
        public let bottom: CGFloat
        public let trailing: CGFloat

        public init(top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
            self.top = top
            self.leading = leading
            self.bottom = bottom
            self.trailing = trailing
        }
    }

    /// Resolves landscape player chrome insets so concentric corner placement never intrudes
    /// into horizontal safe areas (such as the Dynamic Island) or bottom home-indicator clearance.
    public static func landscapeInsets(
        concentricEdge: CGFloat?,
        safeTop: CGFloat,
        safeLeading: CGFloat,
        safeBottom: CGFloat,
        safeTrailing: CGFloat,
        windowTop: CGFloat,
        windowLeading: CGFloat,
        windowBottom: CGFloat,
        windowTrailing: CGFloat,
        edgeInset: CGFloat,
        statusBottomEdge: CGFloat
    ) -> ResolvedEdgeInsets {
        let safeLeadingInset = max(safeLeading, windowLeading) + edgeInset
        let safeTrailingInset = max(safeTrailing, windowTrailing) + edgeInset
        if let concentricEdge {
            return ResolvedEdgeInsets(
                top: concentricEdge,
                leading: max(concentricEdge, safeLeadingInset),
                bottom: max(concentricEdge, max(safeBottom, windowBottom)),
                trailing: max(concentricEdge, safeTrailingInset)
            )
        }
        return ResolvedEdgeInsets(
            top: max(max(safeTop, windowTop) + edgeInset, statusBottomEdge),
            leading: safeLeadingInset,
            bottom: max(safeBottom, windowBottom, edgeInset),
            trailing: safeTrailingInset
        )
    }

    /// Vertical live presentation is reserved for compact portrait phone playback.
    /// Expanded (iPad) or landscape fullscreen layouts always use standard player chrome
    /// so exit-fullscreen, lock, and aspect-fit framing remain available.
    public static func usesVerticalLivePresentation(
        declaredOrientation: HostContentOrientation?,
        isPortraitVideo: Bool,
        usesExpandedLayout: Bool,
        hasLandscapeLayout: Bool
    ) -> Bool {
        guard !usesExpandedLayout, !hasLandscapeLayout else { return false }
        if let declaredOrientation {
            return declaredOrientation == .portrait
        }
        return isPortraitVideo
    }

    /// In landscape containers, short-drama surfaces always center so centered playback controls
    /// stay aligned with the video frame regardless of media aspect ratio.
    public static func shortDramaCentersSurface(
        isLandscapeContainer: Bool,
        videoNaturalSize: CGSize?
    ) -> Bool {
        if isLandscapeContainer { return true }
        guard let videoNaturalSize,
              videoNaturalSize.width.isFinite, videoNaturalSize.height.isFinite,
              videoNaturalSize.width > 1, videoNaturalSize.height > 1 else {
            return false
        }
        return videoNaturalSize.width > videoNaturalSize.height
    }

    /// Determines whether two horizontal player control groups must stack into two rows
    /// to avoid overlapping or clipping in narrow (e.g. portrait) desktop player windows.
    public static func wrapsControlGroupsToTwoRows(
        availableWidth: CGFloat,
        leadingWidth: CGFloat,
        additionalLeadingWidth: CGFloat = 0,
        trailingWidth: CGFloat,
        horizontalSpacing: CGFloat
    ) -> Bool {
        leadingWidth + additionalLeadingWidth + horizontalSpacing + trailingWidth > availableWidth
    }

    /// Compact visual metrics for the iOS short-drama landscape bottom bar,
    /// pairing 38pt glass capsules with 44pt minimum accessibility touch targets
    /// and a 14pt visual gap from the 4pt progress rail without overlapping hit areas.
    public enum ShortDramaLandscapeControlMetrics {
        public static let visualHeight: CGFloat = 38
        public static let minTouchTarget: CGFloat = 44
        public static let visibleTrackHeight: CGFloat = 4
        public static let targetTrackToControlVisualGap: CGFloat = 14
        public static let horizontalControlSpacing: CGFloat = 12
        public static let episodePillHorizontalPadding: CGFloat = 12
        public static let ratePillHorizontalPadding: CGFloat = 10

        public static var progressBaselineOffset: CGFloat {
            let railBottomInsetInHitBox = (minTouchTarget - visibleTrackHeight) / 2
            let controlTopInsetInHitBox = (minTouchTarget - visualHeight) / 2
            return railBottomInsetInHitBox + controlTopInsetInHitBox - targetTrackToControlVisualGap
        }
    }

    /// Formats the compact short-drama landscape episode pill label.
    /// Falls back to "选集" when no valid positive episode number is available.
    public static func shortDramaLandscapeEpisodeLabel(episodeNumber: Int?) -> String {
        guard let episodeNumber, episodeNumber > 0 else { return "选集" }
        return "选集 · 第\(episodeNumber)集"
    }

    /// Resolved horizontal rail inset and physical bottom inset for portrait short-drama chrome.
    public struct ShortDramaPortraitChromeInsets: Sendable, Equatable {
        public let horizontal: CGFloat
        public let physicalBottom: CGFloat

        public init(horizontal: CGFloat, physicalBottom: CGFloat) {
            self.horizontal = horizontal
            self.physicalBottom = physicalBottom
        }
    }

    /// Resolves portrait short-drama horizontal rail and physical-bottom insets.
    /// On fullscreen displays with concentric bottom corners, left, right, and physical bottom
    /// align concentrically (22pt on Pro Max) without double-stacking bottom safe area.
    /// Displays without concentric bottom corners (or windowed/iPad layouts) fall back cleanly.
    public static func shortDramaPortraitChromeInsets(
        bottomCornerRadius: CGFloat?,
        controlSize: CGFloat = 44,
        safeAreaBottom: CGFloat,
        fallbackHorizontal: CGFloat = 16,
        maximumConcentricInset: CGFloat = 22,
        minimumConcentricInset: CGFloat = 8,
        minimumPhysicalBottom: CGFloat = 20
    ) -> ShortDramaPortraitChromeInsets {
        if let bottomCornerRadius, bottomCornerRadius > 0 {
            let concentric = min(
                maximumConcentricInset,
                max(minimumConcentricInset, bottomCornerRadius - controlSize / 2)
            )
            return ShortDramaPortraitChromeInsets(
                horizontal: concentric,
                physicalBottom: max(concentric, minimumPhysicalBottom)
            )
        }
        return ShortDramaPortraitChromeInsets(
            horizontal: fallbackHorizontal,
            physicalBottom: max(safeAreaBottom, minimumPhysicalBottom)
        )
    }

    /// Vertical center offset aligning safe-area-hosted stage overlays (center play button and
    /// seek readout) with the full-viewport playback surface inside the short-drama stage.
    public static func shortDramaStageCenterOffset(
        isLandscape: Bool,
        safeTop: CGFloat,
        safeBottom: CGFloat
    ) -> CGFloat {
        if isLandscape {
            return (safeBottom - safeTop) / 2
        }
        return -safeTop / 2
    }
}
