import AngelLiveCore
import JXSegmentedView
import SwiftUI
import UIKit

/// 整个列表共用一个全局页头。切换内容时保留同一个 JX 实例及其指示线动画。
final class FavoriteCategorySwitcher: UICollectionReusableView, JXSegmentedViewDelegate {
    static let kind = "FavoriteCategorySwitcher"
    private let strip = MainCategorySegmentedView()
    private let source = JXSegmentedTitleDataSource()
    private let segments = FavoriteContentSegment.allCases
    private weak var page: FavoritePageState?
    private let stack = UIStackView()
    private var controls: (UIView & UIContentView)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = FavoritePosterHeaderMetrics.segmentSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(strip)
        addSubview(stack)
        NSLayoutConstraint.activate([
            strip.heightAnchor.constraint(equalToConstant: MainCategoryStyle.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(page: FavoritePageState, favorites: AppFavoriteModel, margin: CGFloat) {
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

        let showControls = page.segment == .onDemand && !favorites.onDemandRoomList.isEmpty
        if showControls {
            let content = UIHostingConfiguration {
                FavoriteOnDemandControls(page: page, favorites: favorites)
                    .padding(.horizontal, margin)
            }.margins(.all, 0)
            if let controls {
                controls.configuration = content
            } else {
                let row = content.makeContentView()
                stack.addArrangedSubview(row)
                controls = row
            }
        }
        controls?.isHidden = !showControls
        setNeedsLayout()
    }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: attributes.size.width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        attributes.size.height = ceil(size.height)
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
