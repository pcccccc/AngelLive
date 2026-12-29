import Foundation

public enum PlatformGridDensity: String, Codable, Sendable, CaseIterable, Hashable {
    case comfortable, standard, compact
}

/// 固定列数的网格按整行分配物理像素，余量只分给列间距，两侧外边距保持不变。
public struct RoomGridRowMetrics: Equatable, Sendable {
    public let itemWidth: CGFloat
    public let spacing: CGFloat

    public init(containerWidth: CGFloat, horizontalPadding: CGFloat, columns: Int,
                minimumSpacing: CGFloat, displayScale: CGFloat) {
        precondition(columns > 0)
        let reserved = 2 * horizontalPadding + CGFloat(columns - 1) * minimumSpacing
        guard displayScale > 0 else {
            itemWidth = max(0, containerWidth - reserved) / CGFloat(columns)
            spacing = minimumSpacing
            return
        }
        // 分屏宽度可能含 1/3 pt，先换算整行像素再整除，避免单卡先除后乘损失一个像素。
        let pixels = max(0, (containerWidth * displayScale).rounded(.down) - reserved * displayScale)
        itemWidth = (pixels / CGFloat(columns)).rounded(.down) / displayScale
        let remainder = containerWidth - reserved - itemWidth * CGFloat(columns)
        spacing = columns > 1 ? minimumSpacing + max(0, remainder) / CGFloat(columns - 1) : minimumSpacing
    }
}

/// iOS 列表、收藏、历史、搜索和首页共用。传入宽度已扣除容器左右安全区。
public struct PosterGridMetrics: Equatable, Sendable {
    /// 与导航栏和分类栏共用外边距，密度只改变列数和纵向排版。
    public static func pageMargin(for containerWidth: CGFloat) -> CGFloat {
        containerWidth >= 414 ? 20 : 16
    }

    public let columns: Int
    public let horizontalPadding: CGFloat
    public let interitemSpacing: CGFloat = 12
    public let lineSpacing: CGFloat
    public let row: RoomGridRowMetrics
    public var itemWidth: CGFloat { row.itemWidth }
    public let railWidth: CGFloat
    public let compact: Bool

    public init(containerWidth: CGFloat, isPad: Bool, isLandscape: Bool,
                density: PlatformGridDensity, isAccessibilityCategory: Bool, displayScale: CGFloat = 0) {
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
        } else if isPad && containerWidth >= 720 {
            columns = 4 + step
        } else if isPad || isLandscape {
            columns = 3 + step
        } else {
            columns = isAccessibilityCategory ? 2 : 2 + step
        }
        row = RoomGridRowMetrics(containerWidth: containerWidth, horizontalPadding: horizontalPadding,
                                columns: columns, minimumSpacing: interitemSpacing, displayScale: displayScale)
        let bounds: ClosedRange<CGFloat> = switch density {
        case .comfortable: 156...216
        case .standard: 132...184
        case .compact: 112...156
        }
        railWidth = min(bounds.upperBound, max(bounds.lowerBound, row.itemWidth))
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
    /// 滚到末尾时，安全区以外额外保留的内容间距。
    public static let gridBottomInset: CGFloat = 20

    public static func showsIndicator(itemCount: Int) -> Bool { itemCount > 1 }
}

/// iOS 直播网格、横滑卡片和骨架共用。首页的多行标题由 SwiftUI 自然测高。
public enum LiveRoomCardMetrics {
    public static let infoSpacing: CGFloat = 8
    public static let metadataSpacing: CGFloat = 2
    public static let avatarSize: CGFloat = 32
    public static let titleSize: CGFloat = 14

    public static func height(coverHeight: CGFloat, titleLineHeight: CGFloat,
                              subtitleLineHeight: CGFloat, compact: Bool) -> CGFloat {
        let textHeight = ceil(titleLineHeight) + metadataSpacing + ceil(subtitleLineHeight)
        return ceil(coverHeight + infoSpacing + max(compact ? 0 : avatarSize, textHeight))
    }
}

/// iOS 搜索页按可见边缘计距，平台菜单的点击区域同时提供上下留白。
public enum SearchResultMetrics {
    public static let platformHitHeight: CGFloat = 44
    public static let posterRadius: CGFloat = 14
    public static let liveRowSpacing: CGFloat = 16
    public static let sectionSpacing: CGFloat = 26

    public static func contentTopInset(belowPlatform: Bool, labelSize: CGFloat) -> CGFloat {
        let labelInset = belowPlatform ? max(0, (platformHitHeight - labelSize) / 2) : 0
        return max(0, 14 - labelInset)
    }

    public static func platformTopInset(belowPicker: Bool, labelSize: CGFloat) -> CGFloat {
        // 系统搜索框下沿已带约 10pt 留白。插入类型选择器时从选择器底部重新计距。
        contentTopInset(belowPlatform: true, labelSize: labelSize) - (belowPicker ? 0 : 10)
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
        case .comfortable: (18, 22)
        case .standard: (16, 22)
        case .compact: (12, 20)
        }
    }
}

/// 封面、文字组和宿主测高共用。电视卡固定六列，副标题始终使用短版。
public enum PosterCardMetrics: Sendable {
    case standard, television

    public static let aspectRatio = 2.0 / 3.0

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
