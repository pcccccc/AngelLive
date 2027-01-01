import CoreGraphics
import Foundation

public struct LogoColor: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public func contrast(with other: Self) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func tint(_ base: Double, amount: Double) -> Self {
        let neutral = (1 - amount) * base
        return Self(red: neutral + amount * red, green: neutral + amount * green, blue: neutral + amount * blue)
    }
}

public struct LogoPalette: Equatable, Sendable {
    public enum Backdrop: Sendable, Equatable {
        case secondary
        case neutral(LogoColor)
        case tinted(LogoColor)

        public var color: LogoColor? {
            switch self {
            case .secondary: nil
            case .neutral(let color), .tinted(let color): color
            }
        }
    }

    public let dominant: LogoColor?
    public let transparentFraction: Double
    public let hasWhiteBackground: Bool
    public let contentBounds: CGRect
    public var luminance: Double? { dominant?.luminance }

    public static let empty = Self(dominant: nil, transparentFraction: 1, hasWhiteBackground: false,
                                   contentBounds: .zero)

    private struct Bin {
        var weight = 0.0
        var red = 0.0, green = 0.0, blue = 0.0

        mutating func add(_ r: Int, _ g: Int, _ b: Int, weight w: Double) {
            weight += w
            red += Double(r) * w
            green += Double(g) * w
            blue += Double(b) * w
        }

        var color: LogoColor {
            .init(red: red / weight / 255, green: green / weight / 255, blue: blue / weight / 255)
        }
    }

    /// 采样只用于颜色和边界统计，向宿主返回的图像仍保留原始比例和透明通道。
    public static func sample(_ image: CGImage) -> Self {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return .empty }
        var bins: [Int: Bin] = [:]
        var transparent = 0, whiteBorder = 0, border = 0, opaque = 0
        var left = side, right = 0, top = side, bottom = 0
        for offset in 0..<(side * side) {
            let x = offset % side, y = offset / side
            let edge = min(x, y, side - 1 - x, side - 1 - y) < 3
            if edge { border += 1 }
            let i = offset * 4
            let alpha = Int(pixels[i + 3])
            if alpha < 32 { transparent += 1; continue }
            if alpha > 242 { opaque += 1 }
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
            let r = min(255, Int(pixels[i]) * 255 / alpha)
            let g = min(255, Int(pixels[i + 1]) * 255 / alpha)
            let b = min(255, Int(pixels[i + 2]) * 255 / alpha)
            let white = min(r, g, b) > 236
            if edge && white && alpha > 242 { whiteBorder += 1 }
            let neutral = white || max(r, g, b) < 20
            let weight = Double(alpha) / 255 * (neutral ? (edge ? 0.04 : 0.35) : 1)
            let key = (r >> 5) << 6 | (g >> 5) << 3 | (b >> 5)
            bins[key, default: Bin()].add(r, g, b, weight: weight)
        }
        guard let winner = bins.max(by: { ($0.value.weight, $0.key) < ($1.value.weight, $1.key) }) else { return .empty }
        let scale = 1.0 / CGFloat(side)
        return Self(dominant: winner.value.color, transparentFraction: Double(transparent) / Double(side * side),
                    hasWhiteBackground: whiteBorder * 4 >= border * 3 && opaque * 10 >= side * side * 9,
                    contentBounds: CGRect(x: CGFloat(left) * scale, y: CGFloat(top) * scale,
                                          width: CGFloat(right - left + 1) * scale, height: CGFloat(bottom - top + 1) * scale))
    }

    public func backdrop(dark: Bool, increasedContrast: Bool, reduceTransparency: Bool = false) -> Backdrop {
        guard let dominant else { return .secondary }
        if hasWhiteBackground {
            let base = increasedContrast ? 1 : (dark ? 0.88 : 0.965)
            return .neutral(dominant.tint(base, amount: 0))
        }
        let amount = increasedContrast ? 0 : (reduceTransparency ? 0.035 : 0.085)
        let light = dominant.tint(increasedContrast ? 1 : (dark ? 0.90 : 0.98), amount: amount)
        let deep = dominant.tint(increasedContrast ? 0 : (dark ? 0.075 : 0.15), amount: amount)
        let preferred = dark ? deep : light
        if !increasedContrast && dominant.contrast(with: preferred) >= 4.5 { return .tinted(preferred) }
        let chooseLight = dominant.contrast(with: light) >= dominant.contrast(with: deep)
        let chosen = chooseLight ? light : deep
        if dominant.contrast(with: chosen) < 4.5 {
            let black = dominant.tint(0, amount: 0)
            let white = dominant.tint(1, amount: 0)
            return .neutral(dominant.contrast(with: white) > dominant.contrast(with: black) ? white : black)
        }
        return .tinted(chosen)
    }
}
