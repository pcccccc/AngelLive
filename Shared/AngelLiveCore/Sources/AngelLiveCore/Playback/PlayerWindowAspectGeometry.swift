import CoreGraphics
import Foundation

/// Pure window aspect-ratio and sizing math for standalone desktop playback windows.
///
/// Keeps landscape and portrait media proportional inside the visible screen bounds
/// without letting portrait streams stretch the window past the screen height, and
/// remembers per-orientation sizes across cross-orientation room switches.
public enum PlayerWindowAspectGeometry {
    public enum Orientation: Sendable, Equatable {
        case landscape
        case portrait
    }

    public struct OrientationMemory: Sendable, Equatable {
        public var landscapeContentSize: CGSize?
        public var portraitContentSize: CGSize?

        public init(landscapeContentSize: CGSize? = nil, portraitContentSize: CGSize? = nil) {
            self.landscapeContentSize = landscapeContentSize
            self.portraitContentSize = portraitContentSize
        }
    }

    public static let defaultAspectRatio = CGSize(width: 16, height: 9)
    public static let defaultLandscapeContentSize = CGSize(width: 1280, height: 720)
    public static let minimumAspectRatio: CGFloat = 0.25
    public static let maximumAspectRatio: CGFloat = 4.0

    private static let landscapeMinWidth: CGFloat = 480
    private static let landscapeMinHeight: CGFloat = 240
    private static let portraitMinWidth: CGFloat = 300
    private static let portraitMinHeight: CGFloat = 360
    private static let maxScreenWidthFraction: CGFloat = 0.94
    private static let maxScreenHeightFraction: CGFloat = 0.92

    public static func sanitizedAspectRatio(from naturalSize: CGSize) -> CGSize? {
        guard naturalSize.width.isFinite,
              naturalSize.height.isFinite,
              naturalSize.width > 0,
              naturalSize.height > 0 else {
            return nil
        }
        let ratio = naturalSize.width / naturalSize.height
        guard ratio.isFinite, ratio > 0 else { return nil }
        if ratio < minimumAspectRatio {
            return CGSize(width: minimumAspectRatio, height: 1)
        }
        if ratio > maximumAspectRatio {
            return CGSize(width: maximumAspectRatio, height: 1)
        }
        return naturalSize
    }

    public static func orientation(for size: CGSize) -> Orientation {
        size.width >= size.height ? .landscape : .portrait
    }

    public static func aspectRatiosMatch(
        _ lhs: CGSize,
        _ rhs: CGSize,
        relativeTolerance: CGFloat = 0.008
    ) -> Bool {
        guard lhs.width > 0, lhs.height > 0, rhs.width > 0, rhs.height > 0 else { return false }
        let lhsRatio = lhs.width / lhs.height
        let rhsRatio = rhs.width / rhs.height
        let denom = max(lhsRatio, rhsRatio)
        guard denom > 0 else { return false }
        return abs(lhsRatio - rhsRatio) / denom <= relativeTolerance
    }

    public static func minimumContentSize(
        for aspectRatio: CGSize,
        maxContentBounds: CGSize
    ) -> CGSize {
        let ratio = max(minimumAspectRatio, min(maximumAspectRatio, aspectRatio.width / max(aspectRatio.height, 1e-6)))
        let rawSize: CGSize
        switch orientation(for: aspectRatio) {
        case .landscape:
            let height = max(landscapeMinHeight, landscapeMinWidth / ratio)
            rawSize = CGSize(width: height * ratio, height: height)
        case .portrait:
            let width = max(portraitMinWidth, portraitMinHeight * ratio)
            rawSize = CGSize(width: width, height: width / ratio)
        }
        let maxW = max(1, maxContentBounds.width)
        let maxH = max(1, maxContentBounds.height)
        let scale = min(1, min(maxW / rawSize.width, maxH / rawSize.height))
        let width = max(1, (rawSize.width * scale).rounded())
        let height = max(1, (width / ratio).rounded())
        return CGSize(width: width, height: height)
    }

    public static func updatedMemory(
        _ memory: OrientationMemory,
        recording contentSize: CGSize,
        for aspectRatio: CGSize
    ) -> OrientationMemory {
        guard contentSize.width.isFinite,
              contentSize.height.isFinite,
              contentSize.width > 0,
              contentSize.height > 0 else {
            return memory
        }
        var updated = memory
        switch orientation(for: aspectRatio) {
        case .landscape:
            updated.landscapeContentSize = contentSize
        case .portrait:
            updated.portraitContentSize = contentSize
        }
        return updated
    }

    public static func fittedContentSize(
        for aspectRatio: CGSize,
        currentContentSize: CGSize,
        maxContentBounds: CGSize,
        memory: OrientationMemory
    ) -> CGSize {
        let safeAspect = sanitizedAspectRatio(from: aspectRatio) ?? defaultAspectRatio
        let ratio = safeAspect.width / safeAspect.height
        let targetOrientation = orientation(for: safeAspect)
        let hasCurrent = currentContentSize.width.isFinite && currentContentSize.height.isFinite
            && currentContentSize.width > 0 && currentContentSize.height > 0
        let currentOrientation = hasCurrent ? orientation(for: currentContentSize) : .landscape

        let hardMaxW = max(1, maxContentBounds.width)
        let hardMaxH = max(1, maxContentBounds.height)
        let softMaxW = max(1, hardMaxW * maxScreenWidthFraction)
        let softMaxH = max(1, hardMaxH * maxScreenHeightFraction)
        let minSize = minimumContentSize(for: safeAspect, maxContentBounds: maxContentBounds)

        var candidate: CGSize
        if hasCurrent, targetOrientation == currentOrientation, aspectRatiosMatch(currentContentSize, safeAspect) {
            candidate = currentContentSize
        } else if targetOrientation == currentOrientation {
            switch targetOrientation {
            case .landscape:
                let width = hasCurrent ? currentContentSize.width : defaultLandscapeContentSize.width
                candidate = CGSize(width: width, height: width / ratio)
            case .portrait:
                let height = hasCurrent ? currentContentSize.height : defaultLandscapeContentSize.height
                candidate = CGSize(width: height * ratio, height: height)
            }
        } else {
            switch targetOrientation {
            case .portrait:
                let baseHeight: CGFloat
                if let saved = memory.portraitContentSize, saved.height > 0 {
                    baseHeight = saved.height
                } else if hasCurrent {
                    baseHeight = currentContentSize.height
                } else {
                    baseHeight = defaultLandscapeContentSize.height
                }
                candidate = CGSize(width: baseHeight * ratio, height: baseHeight)
            case .landscape:
                if let saved = memory.landscapeContentSize, saved.width > 0 {
                    candidate = CGSize(width: saved.width, height: saved.width / ratio)
                } else {
                    let baseHeight = hasCurrent ? currentContentSize.height : defaultLandscapeContentSize.height
                    candidate = CGSize(width: baseHeight * ratio, height: baseHeight)
                }
            }
        }

        // Preserve user-sized windows that already fill more than the soft fraction,
        // while still capping programmatic reshapes to a comfortable screen margin.
        let capW = hasCurrent && targetOrientation == currentOrientation && aspectRatiosMatch(currentContentSize, safeAspect)
            ? hardMaxW : softMaxW
        let capH = hasCurrent && targetOrientation == currentOrientation && aspectRatiosMatch(currentContentSize, safeAspect)
            ? hardMaxH : softMaxH

        if candidate.width > capW || candidate.height > capH {
            let downScale = min(capW / candidate.width, capH / candidate.height)
            candidate = CGSize(width: candidate.width * downScale, height: candidate.height * downScale)
        }
        if candidate.width < minSize.width || candidate.height < minSize.height {
            let upScale = max(minSize.width / max(candidate.width, 1e-6), minSize.height / max(candidate.height, 1e-6))
            candidate = CGSize(width: candidate.width * upScale, height: candidate.height * upScale)
            if candidate.width > hardMaxW || candidate.height > hardMaxH {
                let clampScale = min(hardMaxW / candidate.width, hardMaxH / candidate.height)
                candidate = CGSize(width: candidate.width * clampScale, height: candidate.height * clampScale)
            }
        }

        let roundedWidth = max(1, candidate.width.rounded())
        let roundedHeight = max(1, (roundedWidth / ratio).rounded())
        return CGSize(width: roundedWidth, height: roundedHeight)
    }

    public static func fittedWindowFrame(
        targetContentSize: CGSize,
        currentWindowFrame: CGRect,
        chromeDelta: CGSize,
        visibleScreenFrame: CGRect
    ) -> CGRect {
        let frameWidth = max(1, targetContentSize.width + max(0, chromeDelta.width))
        let frameHeight = max(1, targetContentSize.height + max(0, chromeDelta.height))
        var originX = currentWindowFrame.midX - frameWidth / 2
        var originY = currentWindowFrame.midY - frameHeight / 2

        let maxOriginX = max(visibleScreenFrame.minX, visibleScreenFrame.maxX - frameWidth)
        let maxOriginY = max(visibleScreenFrame.minY, visibleScreenFrame.maxY - frameHeight)
        originX = min(max(originX, visibleScreenFrame.minX), maxOriginX)
        originY = min(max(originY, visibleScreenFrame.minY), maxOriginY)

        return CGRect(
            x: originX.rounded(),
            y: originY.rounded(),
            width: frameWidth.rounded(),
            height: frameHeight.rounded()
        )
    }
}
