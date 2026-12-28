import AngelLiveCore
import JXSegmentedView
import SwiftUI
import UIKit

/// 收藏页只有一份活动列表，分类切换和列表重建都由 page.segment 驱动。
struct FavoriteCategorySwitcher: UIViewControllerRepresentable {
    let page: FavoritePageState
    let onDemandTitle: String

    func makeUIViewController(context: Context) -> Controller {
        Controller(page: page, onDemandTitle: onDemandTitle)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(page: page, onDemandTitle: onDemandTitle)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restoreTitleMargin()
    }

    final class Controller: UIViewController, JXSegmentedViewDelegate {
        private let strip = JXSegmentedView()
        private let source = JXSegmentedTitleDataSource()
        private let segments = FavoriteContentSegment.allCases
        private var page: FavoritePageState
        private weak var adjustedBar: UINavigationBar?
        private var previousLeadingMargin: CGFloat = 0

        init(page: FavoritePageState, onDemandTitle: String) {
            self.page = page
            super.init(nibName: nil, bundle: nil)
            source.titles = [FavoriteContentSegment.live.displayTitle, onDemandTitle]
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            view = strip
            if let index = segments.firstIndex(of: page.segment) {
                strip.defaultSelectedIndex = index
            }
            MainCategoryStyle.configure(strip, dataSource: source)
            // 把标题间距平分到两侧触控区，保持文字中心和短底线共轴。
            let inset = AppConstants.Spacing.lg - source.itemSpacing / 2
            strip.contentEdgeInsetLeft = inset
            strip.contentEdgeInsetRight = inset
            source.itemWidthIncrement = source.itemSpacing
            source.itemSpacing = 0
            strip.delegate = self
            configureAccessibility()
        }

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            // 宽屏导航栏默认可能留出 20pt。仅在分类条可见时对齐原生大标题。
            guard let bar = navigationController?.navigationBar,
                  bar.directionalLayoutMargins.leading != AppConstants.Spacing.lg else { return }
            adjustedBar = bar
            previousLeadingMargin = bar.directionalLayoutMargins.leading
            bar.directionalLayoutMargins.leading = AppConstants.Spacing.lg
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            restoreTitleMargin()
        }

        func restoreTitleMargin() {
            if let bar = adjustedBar, bar.directionalLayoutMargins.leading == AppConstants.Spacing.lg {
                bar.directionalLayoutMargins.leading = previousLeadingMargin
            }
            adjustedBar = nil
        }

        func update(page: FavoritePageState, onDemandTitle: String) {
            self.page = page
            if source.titles.last != onDemandTitle {
                source.titles = [FavoriteContentSegment.live.displayTitle, onDemandTitle]
                if isViewLoaded {
                    strip.reloadDataWithoutListContainer()
                    configureAccessibility()
                }
            }
            guard let index = segments.firstIndex(of: page.segment), index != strip.selectedIndex else { return }
            strip.selectItemAt(index: index)
        }

        func segmentedView(_ segmentedView: JXSegmentedView, didSelectedItemAt index: Int) {
            let segment = segments[index]
            if page.segment != segment { page.segment = segment }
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
}
