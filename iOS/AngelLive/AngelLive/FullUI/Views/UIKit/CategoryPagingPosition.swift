import CoreGraphics

struct CategoryPagingPosition {
    let offset: CGFloat
    let minimum: CGFloat
    let maximum: CGFloat

    var hasEarlierContent: Bool { maximum > minimum && offset > minimum }

    func retainsContentBack(selectedIndex: Int, touchedTitles: Self?) -> Bool {
        selectedIndex > 0 || hasEarlierContent || touchedTitles?.hasEarlierContent == true
    }

    /// Velocity is in the pager's local coordinates, including its RTL transform.
    func canPage(with velocity: CGPoint) -> Bool {
        guard abs(velocity.x) > abs(velocity.y), maximum > minimum else { return false }
        return velocity.x > 0 ? hasEarlierContent : offset < maximum
    }
}
