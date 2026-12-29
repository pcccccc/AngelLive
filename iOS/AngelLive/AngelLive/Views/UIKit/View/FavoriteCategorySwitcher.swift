import AngelLiveCore
import JXSegmentedView
import SwiftUI
import UIKit

/// 整个列表共用一个全局页头。切换内容时保留同一个 JX 实例及其指示线动画。
final class FavoriteCategorySwitcher: UICollectionReusableView, JXSegmentedViewDelegate {
    static let kind = "FavoriteCategorySwitcher"
    private typealias Metrics = FavoritePosterHeaderMetrics
    private let strip = MainCategorySegmentedView()
    private let source = JXSegmentedTitleDataSource()
    private let segments = FavoriteContentSegment.allCases
    private weak var page: FavoritePageState?
    private let stack = UIStackView()
    private var headerLayout: Metrics.Layout = .segmentsOnly
    private var filterRow: (UIView & UIContentView)?
    private var inlineSort: (UIView & UIContentView)?
    private var sortTrailing: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = Metrics.segmentSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(strip)
        addSubview(stack)
        NSLayoutConstraint.activate([
            strip.heightAnchor.constraint(equalToConstant: MainCategoryStyle.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: -Metrics.segmentTopTrim)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(page: FavoritePageState, favorites: AppFavoriteModel, margin: CGFloat,
                layout: FavoritePosterHeaderMetrics.Layout) {
        guard let title = page.categoryTitle(in: favorites),
              let index = segments.firstIndex(of: page.segment) else { return }
        self.page = page
        if source.titles.last != title {
            source.titles = [FavoriteContentSegment.live.displayTitle, title]
            if strip.dataSource == nil {
                strip.defaultSelectedIndex = index
                MainCategoryStyle.configure(strip, dataSource: source)
                strip.delegate = self
            } else {
                strip.reloadDataWithoutListContainer()
            }
            configureAccessibility()
        }
        if index != strip.selectedIndex { strip.selectItemAt(index: index) }

        headerLayout = layout
        if layout == .filterRow {
            let content = UIHostingConfiguration {
                FavoriteOnDemandControls(page: page, favorites: favorites)
                    .padding(.horizontal, margin)
            }.margins(.all, 0)
            if let filterRow {
                filterRow.configuration = content
            } else {
                let row = content.makeContentView()
                stack.addArrangedSubview(row)
                filterRow = row
            }
        } else if layout == .inlineSort {
            let content = UIHostingConfiguration { FavoriteSortMenu(page: page) }.margins(.all, 0)
            if let inlineSort {
                inlineSort.configuration = content
            } else {
                // 独立于纵向测高和 JX 宽度。标题中心已比文字与橙线的整体中心高 (6 + 3.5) / 2 pt。
                let menu = content.makeContentView()
                menu.translatesAutoresizingMaskIntoConstraints = false
                addSubview(menu)
                let trailing = menu.trailingAnchor.constraint(equalTo: trailingAnchor)
                NSLayoutConstraint.activate([
                    trailing,
                    menu.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
                    menu.heightAnchor.constraint(greaterThanOrEqualToConstant: Metrics.hitHeight),
                    menu.widthAnchor.constraint(greaterThanOrEqualToConstant: Metrics.hitHeight)
                ])
                sortTrailing = trailing
                inlineSort = menu
            }
            sortTrailing?.constant = -margin
        }
        filterRow?.isHidden = layout != .filterRow
        inlineSort?.isHidden = layout != .inlineSort
        setNeedsLayout()
    }

    // 保留超出页头测量范围的菜单热区和分段原有的上沿触摸范围。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let inlineSort, !inlineSort.isHidden, inlineSort.frame.contains(point) { return true }
        return stack.frame.contains(point) || super.point(inside: point, with: event)
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        var rowHeight = Metrics.hitHeight
        if headerLayout == .filterRow, let filterRow {
            rowHeight = filterRow.systemLayoutSizeFitting(
                CGSize(width: attributes.size.width, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }
        attributes.size.height = headerLayout.height(filterRowHeight: rowHeight)
        return attributes
    }

    func segmentedView(_ segmentedView: JXSegmentedView, didSelectedItemAt index: Int) {
        guard let page, segments.indices.contains(index), page.segment != segments[index] else { return }
        page.segment = segments[index]
    }

    private func configureAccessibility() {
        // 与历史页一样只暴露 JX 的真实选中态，避免集合视图保留上一次点按的状态。
        strip.collectionView.accessibilityElementsHidden = true
        strip.accessibilityElements = segments.enumerated().map { index, segment in
            let element = UIAccessibilityElement(accessibilityContainer: strip)
            element.accessibilityIdentifier = "favorite.type.\(segment.id)"
            element.accessibilityLabel = source.titles[index]
            element.accessibilityTraitsBlock = { [weak strip] in
                strip?.selectedIndex == index ? [.button, .selected] : .button
            }
            element.accessibilityFrameBlock = { [weak strip] in
                let path = IndexPath(item: index, section: 0)
                guard let cell = strip?.collectionView.cellForItem(at: path) else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(cell.bounds, in: cell)
            }
            element.accessibilityActivateBlock = { [weak strip] in
                guard let strip else { return false }
                strip.selectItemAt(index: index)
                return true
            }
            return element
        }
    }
}
