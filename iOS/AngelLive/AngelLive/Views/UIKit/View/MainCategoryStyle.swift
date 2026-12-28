import AngelLiveCore
import UIKit
import SwiftUI
import JXSegmentedView

/// 二级分类右侧可能有管理按钮，页边距仍按整页的安全区宽度计算。
final class MainCategorySegmentedView: JXSegmentedView {
    weak var pageContainer: UIView?
    private var lastMargin: CGFloat?

    override func layoutSubviews() {
        let width = pageContainer?.safeAreaLayoutGuide.layoutFrame.width ?? bounds.width
        let margin = PosterGridMetrics.pageMargin(for: width)
        let needsRefresh = lastMargin != nil && lastMargin != margin
        lastMargin = margin
        contentEdgeInsetLeft = margin
        contentEdgeInsetRight = margin
        super.layoutSubviews()
        // JX 只在首次布局时计算指示条坐标。跨宽度档时保留当前分页与滚动位置。
        if needsRefresh { reloadDataWithoutListContainer() }
    }
}

@MainActor
enum MainCategoryStyle {
    static let height = CategoryBarMetrics.height

    static func configure(_ view: MainCategorySegmentedView, dataSource: JXSegmentedTitleDataSource) {
        view.backgroundColor = .clear
        view.registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) {
            (strip: MainCategorySegmentedView, _: UITraitCollection) in strip.setNeedsLayout()
        }

        dataSource.isItemSpacingAverageEnabled = false
        dataSource.itemWidth = JXSegmentedViewAutomaticDimension
        dataSource.itemWidthIncrement = 0
        dataSource.itemSpacing = CategoryBarMetrics.itemSpacing
        dataSource.titleNormalColor = .secondaryLabel
        dataSource.titleSelectedColor = .label
        dataSource.titleNormalFont = .systemFont(ofSize: CategoryBarMetrics.titleSize, weight: .medium)
        dataSource.titleSelectedFont = .systemFont(ofSize: CategoryBarMetrics.titleSize, weight: .semibold)
        dataSource.isTitleZoomEnabled = false
        dataSource.isTitleColorGradientEnabled = true
        view.dataSource = dataSource

        let indicator = JXSegmentedIndicatorLineView()
        indicator.indicatorWidth = CategoryBarMetrics.indicatorWidth
        indicator.indicatorHeight = CategoryBarMetrics.indicatorHeight
        indicator.indicatorCornerRadius = CategoryBarMetrics.indicatorHeight / 2
        indicator.indicatorColor = UIColor(AppConstants.Colors.accent)
        indicator.verticalOffset = CategoryBarMetrics.indicatorOffset
        view.indicators = [indicator]
    }
}
