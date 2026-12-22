import JXSegmentedView
import UIKit

final class CategoryPagingScrollView: UIScrollView {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer,
           !categoryPosition.canPage(with: panGestureRecognizer.velocity(in: self)) { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let outerPager = view as? CategoryPagingScrollView {
                // Scroll the subcategories first. At either boundary the main pager can take over.
                outerPager.panGestureRecognizer.require(toFail: panGestureRecognizer)
                return
            }
            ancestor = view.superview
        }
    }
}

extension UIScrollView {
    fileprivate var categoryPosition: CategoryPagingPosition {
        CategoryPagingPosition(offset: contentOffset.x, minimum: -adjustedContentInset.left,
                               maximum: contentSize.width - bounds.width + adjustedContentInset.right)
    }

    func preferCategoryNavigationGestures(in navigation: UINavigationController?) {
        guard let navigation, navigation.viewControllers.count > 1 else { return }
        if let edge = navigation.interactivePopGestureRecognizer { panGestureRecognizer.require(toFail: edge) }
        if #available(iOS 26.0, *), let content = navigation.interactiveContentPopGestureRecognizer {
            panGestureRecognizer.require(toFail: content)
        }
    }
}

extension JXSegmentedView {
    func coordinateCategoryPans(in navigation: UINavigationController?) {
        collectionView.preferCategoryNavigationGestures(in: navigation)
        contentScrollView?.preferCategoryNavigationGestures(in: navigation)
    }

    func hasEarlierCategoryContent(from touchedView: UIView?) -> Bool {
        guard let pager = contentScrollView else { return false }
        let touchedTitles = touchedView?.isDescendant(of: collectionView) == true ? collectionView.categoryPosition : nil
        return pager.categoryPosition.retainsContentBack(selectedIndex: selectedIndex, touchedTitles: touchedTitles)
    }
}
