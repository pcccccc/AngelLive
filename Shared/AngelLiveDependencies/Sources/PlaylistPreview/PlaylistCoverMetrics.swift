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

    public var progressLift: CGFloat { televisionSize ? 4 : 3 }
    public var monogramFontSize: CGFloat {
        switch self {
        case .television: 52
        case .televisionSwitcher: 40
        case .switcher: 20
        default: 26
        }
    }

    public func inkFrame(in size: CGSize, aspect: CGFloat, progress: Bool) -> CGRect {
        guard aspect > 0, aspect.isFinite, size.width > 0, size.height > 0 else { return .zero }
        let maxWidth: CGFloat
        let maxHeight: CGFloat
        if aspect < 1.35 {
            maxWidth = size.width * 0.60
            maxHeight = size.height * 0.54
        } else if aspect <= 2.60 {
            maxWidth = size.width * 0.66
            maxHeight = size.height * 0.50
        } else {
            maxWidth = size.width * 0.78
            maxHeight = size.height * 0.38
        }
        // 用完整安全框能容纳的最大等比尺寸。极长字标不截字、不改变纵横比。
        let height = min(maxWidth / aspect, maxHeight)
        let lift: CGFloat = progress ? progressLift : 0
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

    private static func core(_ name: String) -> String {
        let separators = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "-_"))
        var key = name.trimmingCharacters(in: separators).uppercased()
        let suffixes = ["FHD", "UHD", "HD", "4K", "8K", "高清", "超清", "标清", "综合", "频道"]
        while !key.isEmpty {
            let previous = key
            if let suffix = suffixes.first(where: key.hasSuffix) {
                key.removeLast(suffix.count)
            } else if key.last?.isNumber == true {
                while key.last?.isNumber == true { key.removeLast() }
            } else {
                break
            }
            key = key.trimmingCharacters(in: separators)
            if key.isEmpty { return previous }
        }
        return key
    }

    public init(name: String, dark: Bool, increasedContrast: Bool) {
        let key = Self.core(name)
        if let han = key.unicodeScalars.first(where: { $0.properties.isIdeographic }) {
            text = String(han)
        } else {
            let letters = key.utf8.filter { (65...90).contains($0) }
            if !letters.isEmpty {
                text = String(decoding: letters.prefix(4), as: UTF8.self)
            } else {
                text = key.first.map(String.init) ?? "?"
            }
        }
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
