import Foundation
import CoreGraphics

public enum PlaylistCoverSize: Sendable, CaseIterable {
    case standard, compact, desktop, television, switcher, televisionSwitcher

    public var switcher: Bool { self == .switcher || self == .televisionSwitcher }
    public var televisionSize: Bool { self == .television || self == .televisionSwitcher }
    public var metrics: (radius: CGFloat, horizontal: CGFloat, bottom: CGFloat, height: CGFloat, minimum: CGFloat, badge: CGFloat) {
        switch self {
        case .standard: (16, 8, 6, 2.5, 6, 12)
        case .compact: (10, 6, 5, 2, 5, 10)
        case .desktop: (12, 7, 5, 2.5, 6, 11)
        case .television: (18, 12, 10, 4, 10, 20)
        case .switcher: (7, 5, 4, 2, 4, 0)
        case .televisionSwitcher: (14, 10, 8, 3.5, 8, 0)
        }
    }

    public func inkFrame(in size: CGSize, aspect: CGFloat, progress: Bool) -> CGRect {
        guard aspect > 0, aspect.isFinite, size.width > 0, size.height > 0 else { return .zero }
        let maxWidth: CGFloat
        let maxHeight: CGFloat
        if aspect < 1.35 {
            maxWidth = size.width * 0.64
            maxHeight = size.height * 0.60
        } else if aspect <= 2.60 {
            maxWidth = size.width * 0.68
            maxHeight = size.height * 0.56
        } else {
            maxWidth = size.width * 0.80
            maxHeight = size.height * 0.48
        }
        // 用完整安全框能容纳的最大等比尺寸。极长字标不截字、不改变纵横比。
        let height = min(maxWidth / aspect, maxHeight)
        let lift: CGFloat = progress ? (televisionSize ? 4 : 2) : 0
        return CGRect(x: (size.width - height * aspect) / 2, y: (size.height - height) / 2 - lift,
                      width: height * aspect, height: height)
    }
}

public struct PlaylistMonogram: Sendable, Equatable {
    public let text: String
    public let surface: LogoColor
    public let foreground: LogoColor
    public let disc: LogoColor
    public let index: Int

    public init(name: String, dark: Bool, increasedContrast: Bool) {
        var key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while let suffix = ["HD", "4K", "高清", "频道"].first(where: { key.uppercased().hasSuffix($0) && key.count > $0.count }) {
            key.removeLast(suffix.count)
            key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let short = key.count <= 4 && key.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        text = key.isEmpty ? "?" : short ? key.uppercased() : String(key.prefix(1)).uppercased()
        let hash = key.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let colors = [0x3B6FD4, 0x1D8A7E, 0xC95134, 0x6D56C1, 0xB8731E, 0x4A627A]
        index = Int(hash % 6)
        let seed = LogoColor(rgb: colors[index])
        surface = seed.mixed(over: .init(rgb: dark ? 0x1D2028 : 0xFFFFFF), opacity: dark ? 0.18 : 0.10)
        disc = seed.mixed(over: surface, opacity: dark ? 0.15 : 0.10)
        let hsv = seed.hsv
        let ink = LogoColor(hue: hsv.hue, saturation: dark ? hsv.saturation * 0.45 : hsv.saturation,
                            brightness: dark ? 1 : 0.54)
        var adjusted = dark ? ink.mixed(over: surface, opacity: 0.82) : ink
        let limit = increasedContrast ? 5.5 : 4.5
        let extreme = LogoColor(rgb: dark ? 0xFFFFFF : 0)
        while min(adjusted.contrast(with: surface), adjusted.contrast(with: disc)) < limit {
            adjusted = extreme.mixed(over: adjusted, opacity: 0.1)
        }
        foreground = adjusted
    }
}
