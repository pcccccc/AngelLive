//
//  Constants.swift
//  AngelLive
//
//  Created by pangchong on 10/19/25.
//

import SwiftUI
import UIKit
import AngelLiveCore

/// 应用全局常量定义
enum AppConstants {

    // MARK: - Color System

    /// 颜色系统 - 统一管理应用中的所有颜色
    enum Colors {

        // MARK: - Text Colors (文本颜色)

        /// 一级文本颜色 - 用于主标题、重要文本
        static let primaryText = Color.primary

        /// 二级文本颜色 - 用于副标题、次要文本
        static let secondaryText = Color.secondary

        /// 三级文本颜色 - 用于描述文本、辅助信息
        static let tertiaryText = Color(.tertiaryLabel)

        /// 占位符文本颜色
        static let placeholderText = Color.secondary.opacity(0.6)

        // MARK: - Background Colors (背景颜色)

        /// 主背景 - 使用系统自适应背景
        static let primaryBackground = Color(.systemBackground)

        /// 次要背景 - 用于卡片、分组背景
        static let secondaryBackground = Color(.secondarySystemBackground)

        /// 三级背景 - 用于嵌套内容背景
        static let tertiaryBackground = Color(.tertiarySystemBackground)

        /// 毛玻璃材质背景 - 用于浮层、卡片等
        static let materialBackground = Material.ultraThinMaterial

        /// 分组背景 - 用于 Form、List 的分组背景
        static let groupedBackground = Color(.systemGroupedBackground)

        // MARK: - Accent Colors (强调色)

        /// 主题色 - 应用主色调
        static let accent = Color.accentColor

        /// 链接/交互色
        static let link = Color.blue

        /// 成功/正向状态
        static let success = Color.green

        /// 警告状态
        static let warning = Color.orange

        /// 错误/危险状态
        static let error = Color.red

        /// 信息提示
        static let info = Color.blue

        // MARK: - Border & Separator Colors (边框和分割线颜色)

        /// 一级边框颜色 - 用于主要边框
        static let primaryBorder = Color.primary.opacity(0.2)

        /// 二级边框颜色 - 用于次要边框
        static let secondaryBorder = Color.secondary.opacity(0.2)

        /// 分割线颜色
        static let separator = Color(.separator)

        /// 轻度分割线
        static let lightSeparator = Color(.separator).opacity(0.5)

        // MARK: - Shadow Colors (阴影颜色)

        /// 主阴影颜色
        static let primaryShadow = Color.primary.opacity(0.1)

        /// 次要阴影颜色
        static let secondaryShadow = Color.primary.opacity(0.05)

        // MARK: - Overlay Colors (遮罩颜色)

        /// 暗色遮罩 - 用于图片上的文字背景等
        static let darkOverlay = Color.black.opacity(0.3)

        /// 亮色遮罩
        static let lightOverlay = Color.white.opacity(0.3)

        // MARK: - Specific Use Colors (特定用途颜色)

        /// 直播状态 - 正在直播
        static let liveStatus = Color.green

        /// 离线状态
        static let offlineStatus = Color.gray

        /// 卡片背景渐变色（用于占位符等）
        static func placeholderGradient() -> LinearGradient {
            LinearGradient(
                colors: [Color.gray.opacity(0.2), Color.gray.opacity(0.1)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    // MARK: - Spacing System

    /// 间距系统 - 统一管理应用中的间距
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
    }

    // MARK: - Corner Radius

    /// 圆角系统 - 统一管理应用中的圆角
    enum CornerRadius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let round: CGFloat = 999 // 完全圆角
    }

    // MARK: - Shadow

    /// 阴影系统
    enum Shadow {
        static let sm = (color: AppConstants.Colors.primaryShadow, radius: CGFloat(4), x: CGFloat(0), y: CGFloat(2))
        static let md = (color: AppConstants.Colors.primaryShadow, radius: CGFloat(8), x: CGFloat(0), y: CGFloat(4))
        static let lg = (color: AppConstants.Colors.primaryShadow, radius: CGFloat(10), x: CGFloat(0), y: CGFloat(5))
    }

    // MARK: - Player UI

    enum PlayerUI {
        enum Opacity {
            static let overlayLight: CGFloat = 0.3
            static let overlayMedium: CGFloat = 0.5
            static let overlayStrong: CGFloat = 0.6
            static let overlayHeavy: CGFloat = 0.8
            static let backplate: CGFloat = 0.35
        }
    }
    
    enum AspectRatio {
        static let pic = 16.0 / 9.0
        static let compactCardWidthThreshold: CGFloat = 136

        static func cardTitleFont(compatibleWith traits: UITraitCollection?) -> UIFont {
            UIFontMetrics(forTextStyle: .subheadline).scaledFont(
                for: .systemFont(ofSize: LiveRoomCardMetrics.titleSize, weight: .semibold),
                compatibleWith: traits
            )
        }

        /// 封面与两行信息的高度使用卡片实际宽度和所在容器的动态字体。
        static func cardHeight(width cardWidth: CGFloat, traitCollection: UITraitCollection? = nil) -> CGFloat {
            let compact = cardWidth < compactCardWidthThreshold
            let title = compact ? UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
                                : cardTitleFont(compatibleWith: traitCollection)
            let subtitle = UIFont.preferredFont(forTextStyle: compact ? .caption2 : .caption1, compatibleWith: traitCollection)
            return LiveRoomCardMetrics.height(coverHeight: cardWidth / pic, titleLineHeight: title.lineHeight,
                                              subtitleLineHeight: subtitle.lineHeight, compact: compact)
        }

        static func card(width cardWidth: CGFloat) -> CGFloat {
            cardWidth / cardHeight(width: cardWidth)
        }
    }

    // MARK: - Device Detection

    /// 设备类型检测
    enum Device {
        /// 是否为 iPad
        static var isIPad: Bool {
            UIDevice.current.userInterfaceIdiom == .pad
        }

        /// 是否为 iPhone
        static var isIPhone: Bool {
            UIDevice.current.userInterfaceIdiom == .phone
        }

        /// 是否为 Apple TV
        static var isTV: Bool {
            UIDevice.current.userInterfaceIdiom == .tv
        }
    }
}

/// 房间网格和收藏横向列表共用的尺寸。传入宽度已扣除左右安全区。
struct LiveRoomGridMetrics: Equatable {
    let poster: PosterGridMetrics?
    let columns: Int
    let horizontalPadding: CGFloat
    let interitemSpacing: CGFloat
    let lineSpacing: CGFloat
    let horizontalRailVisibleItems: CGFloat
    let horizontalRailItemWidth: CGFloat
    private let row: RoomGridRowMetrics
    var itemWidth: CGFloat { row.itemWidth }
    var gridItemSpacing: CGFloat { row.spacing }

    // 即使列数相同，切换密度或宽度类型也需要重新配置现有卡片。
    private let horizontalSizeClass: UIUserInterfaceSizeClass
    private let density: PlatformGridDensity

    init(
        containerWidth: CGFloat,
        traitCollection: UITraitCollection,
        density: PlatformGridDensity,
        isPad: Bool,
        usesPosters: Bool,
        isPlaylist: Bool = false
    ) {
        horizontalSizeClass = traitCollection.horizontalSizeClass
        self.density = density
        let displayScale = traitCollection.displayScale
        let isAccessibilityCategory = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        poster = usesPosters ? PosterGridMetrics(
            containerWidth: containerWidth, isPad: isPad, isLandscape: traitCollection.verticalSizeClass == .compact,
            density: density, isAccessibilityCategory: isAccessibilityCategory, displayScale: displayScale
        ) : nil
        if let poster {
            columns = poster.columns
            horizontalPadding = poster.horizontalPadding
            interitemSpacing = poster.interitemSpacing
            lineSpacing = poster.lineSpacing
            row = poster.row
            horizontalRailVisibleItems = 0
            horizontalRailItemWidth = 0
            return
        }
        let layout: (columns: Int, gap: CGFloat, line: CGFloat, visible: CGFloat)
        if horizontalSizeClass != .regular {
            layout = switch density {
            case .comfortable: (1, 14, 22, 1.18)
            case .compact where !isAccessibilityCategory: (3, 10, 16, 3.20)
            case .standard, .compact: (2, 15, 22, 2.20)
            }
        } else if containerWidth < 720 {
            layout = switch density {
            case .comfortable: (2, 16, 24, 2.15)
            case .standard: (2, 16, 24, 2.20)
            case .compact: (3, 12, 18, 3.20)
            }
        } else if isPlaylist && isPad && containerWidth >= 1100 {
            layout = switch density {
            case .comfortable: (3, 16, 24, 3.20)
            case .standard: (4, 16, 24, 4.20)
            case .compact: (5, 14, 20, 5.20)
            }
        } else {
            layout = switch density {
            case .comfortable: (2, 16, 24, 2.20)
            case .standard: (3, 16, 24, 3.20)
            case .compact: (containerWidth >= 1100 ? 5 : 4, 14, 20, 4.20)
            }
        }
        horizontalPadding = PosterGridMetrics.pageMargin(for: containerWidth)
        interitemSpacing = layout.gap
        lineSpacing = layout.line
        horizontalRailVisibleItems = layout.visible

        let availableWidth = max(0, containerWidth - 2 * horizontalPadding)
        var count = layout.columns
        while count > 1 && availableWidth <= layout.gap * CGFloat(count - 1) {
            count -= 1
        }
        columns = count
        row = RoomGridRowMetrics(containerWidth: containerWidth, horizontalPadding: horizontalPadding,
                                columns: count, minimumSpacing: layout.gap, displayScale: displayScale)
        let railGaps = ceil(layout.visible) - 1
        horizontalRailItemWidth = max(0, (availableWidth - layout.gap * railGaps) / layout.visible)
    }
}

// MARK: - Convenience Extensions

extension Color {
    /// 快速访问应用颜色
    static let appPrimaryText = AppConstants.Colors.primaryText
    static let appSecondaryText = AppConstants.Colors.secondaryText
    static let appTertiaryText = AppConstants.Colors.tertiaryText
    static let appPrimaryBorder = AppConstants.Colors.primaryBorder
    static let appSecondaryBorder = AppConstants.Colors.secondaryBorder
}
