import CoreGraphics

@main
enum CategoryPagingTests {
    private static let previous = CGPoint(x: 15, y: 2)
    private static let next = CGPoint(x: -15, y: 2)

    static func main() {
        firstPageLeavesBackAvailableAndCanAdvance()
        middlePageAcceptsBothDirections()
        lastPageCanReturnButCannotAdvance()
        undersizedAndSinglePagesYieldInBothDirections()
        verticalAndStationaryTouchesDoNotStartPaging()
        insetAndFractionalOffsetsUseTheActualBoundary()
        selectedOrMovingPageRetainsContentBack()
        onlyTheTouchedTitleStripCanRetainContentBack()
        print("Passed 8 category paging cases")
    }

    private static func firstPageLeavesBackAvailableAndCanAdvance() {
        let page = CategoryPagingPosition(offset: 0, minimum: 0, maximum: 600)
        precondition(!page.hasEarlierContent && !page.canPage(with: previous))
        precondition(page.canPage(with: next))
    }

    private static func middlePageAcceptsBothDirections() {
        let page = CategoryPagingPosition(offset: 300, minimum: 0, maximum: 600)
        precondition(page.hasEarlierContent && page.canPage(with: previous) && page.canPage(with: next))
    }

    private static func lastPageCanReturnButCannotAdvance() {
        let page = CategoryPagingPosition(offset: 600, minimum: 0, maximum: 600)
        precondition(page.hasEarlierContent && page.canPage(with: previous) && !page.canPage(with: next))
    }

    private static func undersizedAndSinglePagesYieldInBothDirections() {
        for end in [-30.0, 0.0] {
            let page = CategoryPagingPosition(offset: 0, minimum: 0, maximum: end)
            precondition(!page.hasEarlierContent && !page.canPage(with: previous) && !page.canPage(with: next))
        }
    }

    private static func verticalAndStationaryTouchesDoNotStartPaging() {
        let page = CategoryPagingPosition(offset: 300, minimum: 0, maximum: 600)
        precondition(!page.canPage(with: CGPoint(x: 3, y: -20)))
        precondition(!page.canPage(with: .zero))
    }

    private static func insetAndFractionalOffsetsUseTheActualBoundary() {
        let leading = CategoryPagingPosition(offset: -12, minimum: -12, maximum: 325)
        let moving = CategoryPagingPosition(offset: -11.5, minimum: -12, maximum: 325)
        precondition(!leading.hasEarlierContent && !leading.canPage(with: previous))
        precondition(moving.hasEarlierContent && moving.canPage(with: previous))
    }

    private static func selectedOrMovingPageRetainsContentBack() {
        let leading = CategoryPagingPosition(offset: 0, minimum: 0, maximum: 600)
        let moving = CategoryPagingPosition(offset: 80, minimum: 0, maximum: 600)
        precondition(!leading.retainsContentBack(selectedIndex: 0, touchedTitles: nil))
        precondition(leading.retainsContentBack(selectedIndex: 1, touchedTitles: nil))
        precondition(moving.retainsContentBack(selectedIndex: 0, touchedTitles: nil))
    }

    private static func onlyTheTouchedTitleStripCanRetainContentBack() {
        let page = CategoryPagingPosition(offset: 0, minimum: 0, maximum: 600)
        let titles = CategoryPagingPosition(offset: 120, minimum: 0, maximum: 190)
        precondition(page.retainsContentBack(selectedIndex: 0, touchedTitles: titles))
        precondition(!page.retainsContentBack(selectedIndex: 0, touchedTitles: page))
        precondition(!page.retainsContentBack(selectedIndex: 0, touchedTitles: nil))
    }
}
