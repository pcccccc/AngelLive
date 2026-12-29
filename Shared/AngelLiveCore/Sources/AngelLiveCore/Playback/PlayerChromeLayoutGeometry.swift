import CoreGraphics
import Foundation

/// Pure layout and presentation rules shared by iOS and macOS player chrome.
public enum PlayerChromeLayoutGeometry {
    /// Messages grow down from the header until the last row reaches the safe bottom edge.
    public struct LiveChatViewport: Equatable, Sendable {
        private static let initialTopInset: CGFloat = 12
        public let topInset: CGFloat
        public let bottomInset: CGFloat
        public let latestOffset: CGFloat

        public init(height: CGFloat, rowsHeight: CGFloat, edgeInset: CGFloat, safeBottom: CGFloat) {
            bottomInset = safeBottom + edgeInset
            let bottomOffset = rowsHeight + bottomInset - height
            // Restore the history inset only once the first row has already scrolled past it.
            topInset = rowsHeight > 0 && bottomOffset < -edgeInset ? Self.initialTopInset : edgeInset
            latestOffset = max(-topInset, bottomOffset)
        }

        public func isNearLatest(offset: CGFloat) -> Bool {
            offset >= latestOffset - 80
        }
    }

    public struct ShortDramaPanelMetrics: Equatable, Sendable {
        public static let contentInset: CGFloat = 20
        public static let drawerVerticalInset: CGFloat = 18
        public let isLandscape: Bool
        public let drawerWidth: CGFloat
        public let trailingClearance: CGFloat

        public init(containerSize: CGSize, safeLeading: CGFloat, safeTrailing: CGFloat) {
            isLandscape = containerSize.width > containerSize.height
            trailingClearance = max(safeTrailing, 20)
            let fullWidth = containerSize.width + safeLeading + safeTrailing
            let preferred = min(380, max(360, 0.38 * fullWidth))
            drawerWidth = min(preferred, max(0, fullWidth - safeLeading - trailingClearance - 20))
        }

        public static func episodeColumns(width: CGFloat, inDrawer: Bool, accessibility: Bool) -> Int {
            let interior = max(44, width - 2 * contentInset)
            let count = accessibility ? 3 : (inDrawer ? 4 : 5)
            return min(count, Int((interior + 8) / (44 + 8)))
        }
    }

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

    /// Resolves landscape player chrome insets so fullscreen rounded displays align all four corner
    /// controls concentrically with the physical display corners (per `0cbd454e`), while non-concentric
    /// or windowed layouts fall back to safe-area + edge insets.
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
        if let concentricEdge {
            return ResolvedEdgeInsets(
                top: concentricEdge,
                leading: concentricEdge,
                bottom: max(concentricEdge, max(safeBottom, windowBottom)),
                trailing: concentricEdge
            )
        }
        let safeLeadingInset = max(safeLeading, windowLeading) + edgeInset
        let safeTrailingInset = max(safeTrailing, windowTrailing) + edgeInset
        return ResolvedEdgeInsets(
            top: max(max(safeTop, windowTop) + edgeInset, statusBottomEdge),
            leading: safeLeadingInset,
            bottom: max(safeBottom, windowBottom, edgeInset),
            trailing: safeTrailingInset
        )
    }

    /// Resolves the horizontal inset for the vertically-centered landscape lock button so it
    /// independently clears the Dynamic Island / left safe area without pulling corner chrome inward.
    public static func landscapeLockInset(
        concentricEdge: CGFloat?,
        safeLeft: CGFloat,
        windowLeft: CGFloat,
        edgeInset: CGFloat = 16
    ) -> CGFloat {
        let safeLeftInset = max(safeLeft, windowLeft) + edgeInset
        return concentricEdge.map { max($0, safeLeftInset) } ?? safeLeftInset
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

    /// Unified 44pt metrics for the iOS short-drama landscape bottom bar,
    /// maintaining a 14pt visual gap from the 4pt progress rail with zero hit-target overlap.
    public enum ShortDramaLandscapeControlMetrics {
        public static let visualHeight: CGFloat = 44
        public static let minTouchTarget: CGFloat = 44
        public static let visibleTrackHeight: CGFloat = 4
        public static let targetTrackToControlVisualGap: CGFloat = 14
        public static let horizontalControlSpacing: CGFloat = 12
        public static let episodePillHorizontalPadding: CGFloat = 14
        public static let ratePillHorizontalPadding: CGFloat = 14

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

    /// The slider keeps its full hit area even when the time labels disappear.
    public struct ShortDramaScrubLayout: Equatable, Sendable {
        private let restingRail: CGRect
        private let activeRail: CGRect

        public init(size: CGSize, leading: CGFloat, trailing: CGFloat, restingRail: CGRect?) {
            activeRail = CGRect(x: leading, y: 0, width: max(0, size.width - leading - trailing), height: size.height)
            self.restingRail = restingRail ?? activeRail
        }

        public func displayedRail(isEditing: Bool, showsScrubFeedback: Bool) -> CGRect {
            isEditing || showsScrubFeedback ? activeRail : restingRail
        }

        // Keep the labeled rail's original time mapping. On the compact rail the outer
        // margins belong to the endpoints, so the thumb never needs to leave the inset.
        public var touchRail: CGRect { restingRail.intersection(activeRail) }

        public static func readoutBottomPadding(landscape: Bool) -> CGFloat {
            // The portrait video ends at the rail center. The landscape spacer ends at the hit area's top.
            let centerBelowSpacer = ShortDramaLandscapeControlMetrics.minTouchTarget / 2
                + ShortDramaLandscapeControlMetrics.progressBaselineOffset
            return 56 - (landscape ? centerBelowSpacer : 0)
        }
    }

    /// Vertical center offset aligning the play button with the full-viewport playback surface.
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
