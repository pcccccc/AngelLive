import Foundation

/// 单日排期的布局决策。使用播出时间作为行标识，避免每一行重复查找现播位置。
public struct PlaylistGuideLayout: Equatable, Sendable {
    public static let anchorY = 0.34
    public static let sidebarWidth: CGFloat = 360
    public let current: Date?
    public let previous: Date?
    public let last: Date?
    private let precedingCount: Int
    private let followingCount: Int

    public init(programmes: [PlaylistProgramme], day: Int, now: Date) {
        last = programmes.last?.id
        if day == 0, let index = programmes.firstIndex(where: { $0.progress(at: now) != nil }) {
            current = programmes[index].id
            previous = index > 0 ? programmes[index - 1].id : nil
            precedingCount = index
            followingCount = programmes.count - index - 1
        } else {
            current = nil
            previous = nil
            precedingCount = 0
            followingCount = 0
        }
    }

    public func showsSeparator(after id: Date) -> Bool {
        id != previous && id != current && id != last
    }

    /// 按原现播锚点附近的完整行定位，避免固定顶栏的下沿穿过首行文字。
    /// 首档之前没有足够的节目时继续用原现播锚点和首部留白。
    public func firstVisibleRow(in programmes: [PlaylistProgramme], viewportHeight: CGFloat,
                                rowHeight: CGFloat = 52) -> Date? {
        guard let current, viewportHeight.isFinite, viewportHeight > 0, rowHeight > 0,
              programmes.indices.contains(precedingCount), programmes[precedingCount].id == current else { return nil }
        let rows = (max(0, viewportHeight - rowHeight) * Self.anchorY / rowHeight).rounded()
        guard rows <= CGFloat(precedingCount) else { return nil }
        return programmes[precedingCount - Int(rows)].id
    }

    /// 用普通行最小高度估算可滚动范围。首档或末档是现播时也为锚点留出空间。
    public func topInset(viewportHeight: CGFloat, drawer: Bool, rowHeight: CGFloat = 52) -> CGFloat {
        let minimum: CGFloat = drawer ? 12 : 2
        guard current != nil else { return minimum }
        return max(minimum, viewportHeight * Self.anchorY - CGFloat(precedingCount) * rowHeight)
    }

    public func bottomInset(viewportHeight: CGFloat, rowHeight: CGFloat = 52) -> CGFloat {
        guard current != nil else { return 20 }
        return max(20, viewportHeight * (1 - Self.anchorY) - CGFloat(followingCount) * rowHeight)
    }

    /// 坐标原点在安全区左上，按可用宽度补足尾距，纵向仅保留一次物理边距。
    public static func drawerFrame(safeSize: CGSize, top: CGFloat, bottom: CGFloat, trailing: CGFloat) -> CGRect {
        let inset: CGFloat = 16
        let right = max(0, safeSize.width - max(0, inset - trailing))
        let width = min(368, max(0, right - inset))
        return CGRect(x: right - width, y: inset - top, width: width,
                      height: max(0, safeSize.height + top + bottom - 2 * inset))
    }
}
