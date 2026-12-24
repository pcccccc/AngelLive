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
}
