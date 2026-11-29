import CoreGraphics

public enum DanmakuAvoidanceMode: Int, CaseIterable, Identifiable, Codable, Sendable {
    case off = 0
    case centerClearance = 1
    case personPriority = 2

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .off: "关闭"
        case .centerClearance: "中心留白"
        case .personPriority: "避开人物"
        }
    }
}

public enum DanmakuVideoDisplayMode: Sendable, Equatable {
    case fit
    case fill
    case stretch
}

public struct DanmakuProtectedZone: Sendable, Equatable {
    public let rect: CGRect
    public let weight: CGFloat

    public init(rect: CGRect, weight: CGFloat = 1) {
        self.rect = rect
        self.weight = weight.isFinite ? min(1, max(0, weight)) : 0
    }
}

public enum DanmakuVideoGeometry {
    public static func displayedVideoRect(
        videoSize: CGSize,
        in containerSize: CGSize,
        mode: DanmakuVideoDisplayMode
    ) -> CGRect {
        guard isPositiveFinite(containerSize) else { return .zero }
        let container = CGRect(origin: .zero, size: containerSize)
        guard mode != .stretch, isPositiveFinite(videoSize) else { return container }
        let horizontal = container.width / videoSize.width
        let vertical = container.height / videoSize.height
        let scale = mode == .fit ? min(horizontal, vertical) : max(horizontal, vertical)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        guard isPositiveFinite(size) else { return container }
        return CGRect(x: (container.width - size.width) / 2,
                      y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    public static func mapVisionNormalizedRect(_ normalized: CGRect, into videoRect: CGRect) -> CGRect {
        guard isUsable(normalized), isUsable(videoRect) else { return .zero }
        let box = normalized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isEmpty else { return .zero }
        return CGRect(x: videoRect.minX + box.minX * videoRect.width,
                      y: videoRect.minY + (1 - box.maxY) * videoRect.height,
                      width: box.width * videoRect.width,
                      height: box.height * videoRect.height)
    }

    public static func centerClearanceRect(in videoRect: CGRect) -> CGRect {
        guard isUsable(videoRect) else { return .zero }
        return CGRect(x: videoRect.minX + videoRect.width * 0.15,
                      y: videoRect.minY + videoRect.height * 0.22,
                      width: videoRect.width * 0.70,
                      height: videoRect.height * 0.54)
    }

    public static func convertVideoZones(
        _ zonesInPlayer: [DanmakuProtectedZone],
        danmakuRectInPlayer: CGRect
    ) -> [DanmakuProtectedZone] {
        guard isUsable(danmakuRectInPlayer) else { return [] }
        return zonesInPlayer.compactMap { zone in
            guard isUsable(zone.rect), zone.weight > 0 else { return nil }
            let visible = zone.rect.intersection(danmakuRectInPlayer)
            guard !visible.isEmpty else { return nil }
            return DanmakuProtectedZone(
                rect: visible.offsetBy(dx: -danmakuRectInPlayer.minX, dy: -danmakuRectInPlayer.minY),
                weight: zone.weight
            )
        }
    }

    private static func isPositiveFinite(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        !rect.isInfinite && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite && isPositiveFinite(rect.size)
    }
}
