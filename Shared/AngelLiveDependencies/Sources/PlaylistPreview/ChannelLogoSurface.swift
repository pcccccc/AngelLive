import SwiftUI

public extension LogoColor {
    var swiftUIColor: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
}

public struct PlaylistCoverProgressBar: View {
    @Environment(\.colorScheme) private var scheme
    let progress: Double?
    let size: PlaylistCoverSize
    let surfaceLuminance: Double
    let photograph: Bool

    public init(progress: Double?, size: PlaylistCoverSize, surfaceLuminance: Double, photograph: Bool = false) {
        self.photograph = photograph
        self.progress = progress
        self.size = size
        self.surfaceLuminance = surfaceLuminance
    }

    public var body: some View {
        if let progress, progress.isFinite, (0...1).contains(progress) {
            let metrics = size.metrics
            let fill = LogoColor(rgb: photograph ? 0xE8522E : (scheme == .dark || size.televisionSize ? 0xE04E2A : 0xD84622))
            GeometryReader { proxy in
                let width = proxy.size.width
                Capsule(style: .continuous)
                    .fill(photograph ? Color.white.opacity(0.32) :
                        (surfaceLuminance < 0.45 ? Color.white.opacity(0.24) : Color.black.opacity(0.11)))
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
    let badge: Bool
    @Environment(\.playlistPhoto) private var photo

    public init(name: String, artwork: PlaylistArtwork?, size: PlaylistCoverSize, progress: Double? = nil,
                avatar: Bool = false, badge: Bool = false) {
        self.badge = badge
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
        if avatar {
            ChannelAvatarView(artwork: artwork, background: background, fallback: fallback, dark: dark)
                .accessibilityHidden(true)
        } else {
            let shape = RoundedRectangle(cornerRadius: size.metrics.radius, style: .continuous)
            shape.fill(background.swiftUIColor)
                .overlay {
                    GeometryReader { proxy in
                        let bounds = proxy.size
                        let visible = progress.map { (0...1).contains($0) } == true
                        if let image = (dark ? nil : artwork?.lightMatte) ?? artwork?.trimmed {
                            let frame = size.inkFrame(in: bounds, aspect: palette.trimmedAspectRatio, progress: visible)
                            Image(decorative: image, scale: 1)
                                .resizable().interpolation(.high).scaledToFit()
                                .frame(width: frame.width, height: frame.height)
                                .colorMultiply(palette.logoMultiply(dark: dark).swiftUIColor)
                                .clipShape(.rect(cornerRadius: subdued ? (size.switcher ? 4 : 6) : 0, style: .continuous))
                                .position(x: frame.midX, y: frame.midY)
                        } else {
                            let diameter = bounds.height * 0.52
                            Text(verbatim: fallback.text)
                                .font(.system(size: size.monogramFontSize, weight: .semibold))
                                .foregroundStyle(fallback.foreground.swiftUIColor)
                                .lineLimit(1).minimumScaleFactor(0.4)
                                .frame(width: size.switcher ? bounds.width * 0.78 : diameter * 0.86, height: diameter)
                                .background {
                                    if !size.switcher { Circle().fill(fallback.disc.swiftUIColor).frame(width: diameter) }
                                }
                                .position(x: bounds.width / 2, y: bounds.height / 2 - (visible ? size.progressLift : 0))
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    PlaylistCoverProgressBar(progress: progress, size: size, surfaceLuminance: background.luminance)
                }
                .overlay {
                    #if !os(tvOS)
                    if photo == nil && subdued && !size.switcher {
                        shape.strokeBorder(.white.opacity(0.08), lineWidth: 1 / scale)
                    }
                    #endif
                }
                .overlay {
                    if let photo {
                        PlaylistPhotoLayer(photo: photo, size: size, progress: progress, badge: badge)
                            .id(photo.candidate.purgeGeneration)
                    }
                }
                #if os(tvOS)
                .modifier(TelevisionPreviewLease())
                #endif
                .accessibilityHidden(true)
        }
    }
}

private struct ChannelAvatarView: View {
    @Environment(\.displayScale) private var displayScale
    let artwork: PlaylistArtwork?
    let background: LogoColor
    let fallback: PlaylistMonogram
    let dark: Bool

    private var ink: LogoColor {
        guard let dominant = artwork?.palette.dominant else { return fallback.foreground }
        let neutral = LogoColor(rgb: background.luminance < 0.18 ? 0xFFFFFF : 0x1C2029)
        return dominant.contrast(with: background) >= 4.5 ? dominant : neutral
    }

    var body: some View {
        Circle().fill(background.swiftUIColor)
            .overlay {
                if let artwork, !artwork.palette.usesAvatarMonogram, let image = artwork.trimmed {
                    GeometryReader { proxy in
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(.high).scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(min(proxy.size.width, proxy.size.height) * 0.18)
                    }
                } else {
                    Text(verbatim: String(fallback.text.prefix(1)))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(ink.swiftUIColor)
                }
            }
            .overlay {
                if !dark && background.luminance >= 0.88 {
                    Circle().strokeBorder(.black.opacity(0.06), lineWidth: 1 / displayScale)
                }
            }
    }
}
