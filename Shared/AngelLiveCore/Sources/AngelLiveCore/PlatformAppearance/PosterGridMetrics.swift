import Foundation

/// iOS 列表和收藏共用。宽度已经扣除容器左右安全区，分屏仍按实际可用宽度分档。
public struct PosterGridMetrics: Equatable, Sendable {
    public let columns: Int
    public let horizontalPadding: CGFloat
    public let interitemSpacing: CGFloat
    public let lineSpacing: CGFloat
    public let itemWidth: CGFloat
    public let railWidth: CGFloat
    public let compact: Bool

    public init(containerWidth: CGFloat, isPad: Bool, isLandscape: Bool,
                density: PlatformGridDensity, isAccessibilityCategory: Bool) {
        let step = switch density {
        case .comfortable: 0
        case .standard: 1
        case .compact: 2
        }
        compact = density == .compact && !isAccessibilityCategory
        if isPad && containerWidth >= 1100 {
            columns = 5 + step
            (horizontalPadding, interitemSpacing, lineSpacing) = (24, 16, 24)
        } else if isPad && containerWidth >= 720 {
            columns = 4 + step
            (horizontalPadding, interitemSpacing, lineSpacing) = (20, 16, 22)
        } else if isPad || isLandscape {
            columns = 3 + step
            (horizontalPadding, interitemSpacing, lineSpacing) = (20, 12, 18)
        } else {
            columns = isAccessibilityCategory ? 2 : 2 + step
            let spacing: (CGFloat, CGFloat, CGFloat) = switch density {
            case .comfortable: (20, 14, 20)
            case .standard: (16, 12, 18)
            case .compact: (14, 8, 14)
            }
            (horizontalPadding, interitemSpacing, lineSpacing) = spacing
        }
        let gaps = interitemSpacing * CGFloat(columns - 1)
        itemWidth = max(0, containerWidth - 2 * horizontalPadding - gaps) / CGFloat(columns)
        let bounds: ClosedRange<CGFloat> = switch density {
        case .comfortable: 156...216
        case .standard: 132...184
        case .compact: 112...156
        }
        railWidth = min(bounds.upperBound, max(bounds.lowerBound, itemWidth))
    }
}

public extension PlatformGridDensity {
    var macPosterCardWidths: ClosedRange<CGFloat> {
        switch self {
        case .comfortable: 180...230
        case .standard: 144...184
        case .compact: 116...150
        }
    }

    var macPosterSpacing: (horizontal: CGFloat, vertical: CGFloat) {
        switch self {
        case .comfortable: (18, 24)
        case .standard: (16, 22)
        case .compact: (12, 18)
        }
    }
}

public enum TVPosterLayout {
    public static let posterGridColumns = 6
    public static let posterCardSpacing: CGFloat = 44
    public static let posterInfoSpacing: CGFloat = 18
    public static let posterFocusOffset: CGFloat = 14
    public static let posterRowSpacing: CGFloat = 56
    public static let posterCardWidth: CGFloat = 256

    public static func cardWidth(in availableWidth: CGFloat) -> CGFloat {
        let gaps = CGFloat(posterGridColumns - 1) * posterCardSpacing
        return min(posterCardWidth, max(0, availableWidth - gaps) / CGFloat(posterGridColumns))
    }
}
