import CoreGraphics
import Foundation

public struct LogoColor: Sendable, Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        func component(_ offset: Double) -> Double {
            let k = (hue * 6 + offset).truncatingRemainder(dividingBy: 6)
            return brightness * (1 - saturation * max(0, min(1, k, 4 - k)))
        }
        self.init(red: component(5), green: component(3), blue: component(1))
    }

    var hsv: (hue: Double, saturation: Double, brightness: Double) {
        let high = max(red, green, blue), range = high - min(red, green, blue)
        guard range > 0 else { return (0, 0, high) }
        let sector: Double
        if high == red { sector = (green - blue) / range }
        else if high == green { sector = (blue - red) / range + 2 }
        else { sector = (red - green) / range + 4 }
        return ((sector < 0 ? sector + 6 : sector) / 6, range / high, high)
    }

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

    func mixed(over base: Self, opacity: Double) -> Self {
        Self(red: red * opacity + base.red * (1 - opacity), green: green * opacity + base.green * (1 - opacity),
             blue: blue * opacity + base.blue * (1 - opacity))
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

        public var surfaceLuminance: Double? { color?.luminance }
    }

    public private(set) var dominant: LogoColor?
    public private(set) var transparentFraction = 1.0
    public private(set) var contentBounds: CGRect = .zero
    public private(set) var trimmedAspectRatio = 0.0
    public private(set) var edgeOpacity = 0.0
    public private(set) var edgeDeviation = 0.0
    public private(set) var matte: LogoColor?
    public private(set) var foregroundLuminance = 0.0
    public private(set) var chromaFraction = 0.0
    public var isAchromatic: Bool { chromaFraction < 0.12 }
    public var hasWhiteBackground: Bool { (matte?.luminance ?? 0) >= 0.82 }
    public var blendsLightMatte: Bool { (matte?.luminance ?? 0) >= 0.88 }
    public var usesAvatarMonogram: Bool { dominant == nil || trimmedAspectRatio > 1.85 || hasWhiteBackground }
    public var luminance: Double? { dominant?.luminance }

    public func logoMultiply(dark: Bool) -> LogoColor {
        if dark && hasWhiteBackground { return .init(rgb: 0xDCE0E8) }
        return .init(rgb: !dark && blendsLightMatte ? 0xF3F5F9 : 0xFFFFFF)
    }
    public static let empty = Self()

    /// 在有界缩略图上取原像素包围盒。仅保存归一化坐标，缓存重解码也沿用同一取样规则。
    private static func bounds(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 12_000_000 / h,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let area = CGRect(x: 0, y: 0, width: w, height: h)
        context.setBlendMode(.copy)
        context.draw(image, in: area)
        return withExtendedLifetime(context) {
            var left = w, right = -1, top = h, bottom = -1
            for y in 0..<h {
                for x in 0..<w where data[(y * w + x) * 4 + 3] >= 11 {
                    left = min(left, x)
                    right = max(right, x)
                    top = min(top, y)
                    bottom = y
                }
            }
            guard right >= left else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }
    }

    private struct Samples {
        var count = 0
        var weight = 0.0
        var sum = SIMD3<Double>.zero
        var squares = SIMD3<Double>.zero
        var light = 0.0

        mutating func append(_ color: LogoColor, weight value: Double) {
            let vector = SIMD3(color.red, color.green, color.blue)
            count += 1
            weight += value
            sum += vector * value
            squares += vector * vector * value
            light += color.luminance * value
        }

        var mean: LogoColor {
            let rgb = sum / weight
            return .init(red: rgb.x, green: rgb.y, blue: rgb.z)
        }

        var deviation: Double {
            let rgb = sum / weight
            return sqrt(max(0, (squares / weight - rgb * rgb).sum() / 3))
        }
    }

    public static func sample(_ image: CGImage) -> Self {
        guard let box = bounds(image), let cropped = image.cropping(to: box),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return .empty }
        var rgba = [UInt8](repeating: 0, count: 32 * 32 * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 32, height: 32,
                                          bitsPerComponent: 8, bytesPerRow: 128, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            return true
        }
        guard drawn else { return .empty }
        var edge = Samples(), ink = Samples()
        var hues = [Samples](repeating: Samples(), count: 36)
        var opaque = 0, chromatic = 0
        for offset in 0..<1024 {
            let x = offset % 32, y = offset / 32, i = offset * 4
            let alpha = Double(rgba[i + 3])
            guard alpha >= 51 else { continue }
            let color = LogoColor(red: min(1, Double(rgba[i]) / alpha), green: min(1, Double(rgba[i + 1]) / alpha),
                                  blue: min(1, Double(rgba[i + 2]) / alpha))
            if min(x, y, 31 - x, 31 - y) < 2 {
                if alpha >= 235 { opaque += 1 }
                edge.append(color, weight: 1)
            }
            ink.append(color, weight: alpha)
            let hsv = color.hsv
            if hsv.saturation >= 0.22, (0.12...0.88).contains(color.luminance) {
                hues[Int((hsv.hue * 36).rounded()) % 36].append(color, weight: alpha)
                chromatic += 1
            }
        }
        guard ink.count > 0 else { return .empty }
        var palette = Self()
        palette.contentBounds = box.applying(.init(scaleX: 1 / CGFloat(image.width), y: 1 / CGFloat(image.height)))
        palette.trimmedAspectRatio = box.width / box.height
        palette.transparentFraction = 1 - Double(ink.count) / 1024 * palette.contentBounds.width * palette.contentBounds.height
        palette.edgeOpacity = Double(opaque) / 240
        palette.edgeDeviation = edge.count == 0 ? 0 : edge.deviation
        if palette.edgeOpacity >= 0.85, palette.edgeDeviation <= 0.06 { palette.matte = edge.mean }
        palette.foregroundLuminance = ink.light / ink.weight
        palette.chromaFraction = Double(chromatic) / Double(ink.count)
        palette.dominant = palette.isAchromatic ? ink.mean : hues.max { $0.weight < $1.weight }?.mean
        return palette
    }

    public func cropped(_ image: CGImage) -> CGImage? {
        guard !contentBounds.isEmpty else { return nil }
        let pixels = contentBounds.applying(.init(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
        return image.cropping(to: CGRect(x: pixels.minX.rounded(), y: pixels.minY.rounded(),
                                         width: pixels.width.rounded(), height: pixels.height.rounded()))
    }

    public func backdrop(dark: Bool, increasedContrast high: Bool, reduceTransparency: Bool = false) -> Backdrop {
        guard let dominant else { return .secondary }
        if let matte, hasWhiteBackground {
            if dark { return .neutral(.init(rgb: 0x20242E)) }
            return .neutral(blendsLightMatte ? logoMultiply(dark: false) : matte)
        }
        let hsv = dominant.hsv
        func neutral(_ lightColor: Int, _ darkColor: Int) -> Backdrop {
            .neutral(.init(rgb: dark ? darkColor : lightColor))
        }
        func tinted(_ s: Double, _ b: Double) -> Backdrop {
            .tinted(.init(hue: hsv.hue, saturation: s, brightness: b))
        }
        if foregroundLuminance > 0.68 {
            if isAchromatic { return high ? neutral(0x1E222B, 0x14171E) : neutral(0x272B36, 0x1C2029) }
            let s = dark ? min(hsv.saturation * 0.30, 0.24) : min(hsv.saturation * 0.42, 0.36)
            return tinted(s, (dark ? 0.18 : 0.24) - (high ? 0.05 : 0))
        }
        if foregroundLuminance < 0.26 {
            if high { return neutral(0xF7F8FA, 0xE4E8EF) }
            if isAchromatic { return neutral(0xF2F4F8, 0xD8DDE6) }
            return dark ? tinted(0.08, 0.85) : tinted(0.06, 0.96)
        }
        if isAchromatic { return neutral(0xF2F4F8, 0x1D2028) }
        let s = dark ? max(0.08, min(0.20, hsv.saturation * 0.22)) : max(0.04, min(0.10, hsv.saturation * 0.10))
        return tinted(s * (high ? 0.5 : 1), dark ? (high ? 0.13 : 0.18) : (high ? 0.97 : 0.95))
    }
}
