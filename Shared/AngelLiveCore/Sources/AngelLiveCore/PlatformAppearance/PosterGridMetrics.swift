import Foundation

/// iOS 列表和收藏共用。宽度已经扣除容器左右安全区，分屏仍按实际可用宽度分档。
public struct PosterGridMetrics: Equatable, Sendable {
    /// 与系统导航栏共用安全区内的可用宽度。密度只控制列数与列间距。
    public static func pageMargin(for containerWidth: CGFloat) -> CGFloat {
        containerWidth >= 414 ? 20 : 16
    }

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
        lineSpacing = compact ? 16 : 18
        horizontalPadding = Self.pageMargin(for: containerWidth)
        if isPad && containerWidth >= 1100 {
            columns = 5 + step
            interitemSpacing = 16
        } else if isPad && containerWidth >= 720 {
            columns = 4 + step
            interitemSpacing = 16
        } else if isPad || isLandscape {
            columns = 3 + step
            interitemSpacing = 12
        } else {
            columns = isAccessibilityCategory ? 2 : 2 + step
            interitemSpacing = switch density {
            case .comfortable: 14
            case .standard: 12
            case .compact: 8
            }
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

/// iOS 文字分栏按字号和指示条的可见边缘定义纵向间距。
public enum CategoryBarMetrics {
    public static let height: CGFloat = 40
    public static let titleSize: CGFloat = 17
    public static let itemSpacing: CGFloat = 24
    public static let indicatorWidth: CGFloat = 20
    public static let indicatorHeight: CGFloat = 3.5
    public static let indicatorOffset: CGFloat = 2
    public static let gridTopInset: CGFloat = 14 - indicatorOffset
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
        case .comfortable: (18, 22)
        case .standard: (16, 22)
        case .compact: (12, 20)
        }
    }
}

/// 封面、文字组和宿主测高共用。电视卡固定六列，副标题始终使用短版。
public enum PosterCardMetrics: Sendable {
    case standard, television

    public var infoSpacing: CGFloat { self == .television ? TVPosterLayout.posterInfoSpacing : 8 }
    public var metadataSpacing: CGFloat { self == .television ? 5 : 3 }
    public var minimumWidthForSourceSuffix: CGFloat? { self == .television ? nil : 160 }
    public var scrimHeight: CGFloat { self == .television ? 76 : 44 }
    public var horizontalInset: CGFloat { self == .television ? 14 : 8 }
    public var bottomInset: CGFloat { self == .television ? 12 : 6 }
    public var trackHeight: CGFloat { self == .television ? 5 : 3 }
    public var badgeToTrackSpacing: CGFloat { self == .television ? 10 : 6 }

    public func metadataHeight(titleLineHeight: CGFloat, subtitleLineHeight: CGFloat) -> CGFloat {
        2 * ceil(titleLineHeight) + metadataSpacing + ceil(subtitleLineHeight)
    }

    public func watchedWidth(fraction: Double, trackWidth: CGFloat) -> CGFloat {
        guard fraction.isFinite, fraction > 0, fraction <= 1, trackWidth > 0 else { return 0 }
        return min(trackWidth, max(self == .television ? 10 : 6, trackWidth * fraction))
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
