import SwiftUI

public extension LogoColor {
    var swiftUIColor: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
}

public struct PlaylistCoverProgressBar: View {
    @Environment(\.colorScheme) private var scheme
    let progress: Double?
    let size: PlaylistCoverSize
    let surfaceLuminance: Double

    public init(progress: Double?, size: PlaylistCoverSize, surfaceLuminance: Double) {
        self.progress = progress
        self.size = size
        self.surfaceLuminance = surfaceLuminance
    }

    public var body: some View {
        if let progress, progress.isFinite, (0...1).contains(progress) {
            let metrics = size.metrics
            let fill = LogoColor(rgb: scheme == .dark || size.televisionSize ? 0xE04E2A : 0xD84622)
            GeometryReader { proxy in
                let width = proxy.size.width
                Capsule(style: .continuous)
                    .fill(surfaceLuminance < 0.45 ? Color.white.opacity(0.24) : Color.black.opacity(0.11))
                    .overlay(alignment: .leading) {
                        Capsule(style: .continuous).fill(fill.swiftUIColor)
                            .frame(width: min(width, max(metrics.minimum, width * progress)))
                    }
            }
            .frame(height: metrics.height)
            .padding(.horizontal, metrics.horizontal)
            .padding(.bottom, metrics.bottom)
            .accessibilityHidden(true)
        }
    }
}

public struct ChannelLogoSurface: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    let name: String
    let artwork: PlaylistArtwork?
    let size: PlaylistCoverSize
    let progress: Double?
    let avatar: Bool

    public init(name: String, artwork: PlaylistArtwork?, size: PlaylistCoverSize, progress: Double? = nil,
                avatar: Bool = false) {
        self.name = name
        self.artwork = artwork
        self.size = size
        self.progress = progress
        self.avatar = avatar
    }

    public var body: some View {
        let dark = scheme == .dark || size.televisionSize
        let high = contrast == .increased
        let palette = artwork?.palette ?? .empty
        let subdued = dark && palette.hasWhiteBackground
        let fallback = PlaylistMonogram(name: name, dark: dark, increasedContrast: high)
        let background = palette.backdrop(dark: dark, increasedContrast: high).color ?? fallback.surface
        let shape = RoundedRectangle(cornerRadius: avatar ? 100 : size.metrics.radius, style: .continuous)
        background.swiftUIColor
            .overlay {
                GeometryReader { proxy in
                    let bounds = proxy.size
                    let visible = progress.map { (0...1).contains($0) } == true
                    let frame = size.inkFrame(in: bounds, aspect: palette.trimmedAspectRatio, progress: visible)
                    if let image = artwork?.trimmed {
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(.high).scaledToFit()
                            .frame(width: frame.width, height: frame.height)
                            .colorMultiply(subdued ? LogoColor(rgb: 0xDCE0E8).swiftUIColor : .white)
                            .clipShape(.rect(cornerRadius: subdued ? (size.switcher ? 4 : 6) : 0, style: .continuous))
                            .position(x: frame.midX, y: frame.midY)
                    } else {
                        let diameter = bounds.height * (avatar ? 0.95 : 0.58)
                        Text(verbatim: fallback.text)
                            .font(.system(size: diameter * 0.54, weight: .semibold, design: .rounded))
                            .foregroundStyle(fallback.foreground.swiftUIColor)
                            .lineLimit(1).minimumScaleFactor(0.48)
                            .frame(width: diameter * (size.switcher ? 1.6 : 0.86), height: diameter)
                            .background {
                                if !avatar && !size.switcher { Circle().fill(fallback.disc.swiftUIColor).frame(width: diameter) }
                            }
                            .position(x: bounds.width / 2, y: bounds.height / 2 - (visible ? size.televisionSize ? 4 : 2 : 0))
                    }
                }
            }
            .overlay(alignment: .bottom) {
                PlaylistCoverProgressBar(progress: progress, size: size, surfaceLuminance: background.luminance)
            }
            .clipShape(shape)
            .overlay {
                #if !os(tvOS)
                if subdued && !avatar && !size.switcher {
                    shape.strokeBorder(.white.opacity(0.08), lineWidth: 1 / scale)
                }
                #endif
            }
            .accessibilityHidden(true)
    }
}
