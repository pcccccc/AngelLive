import AngelLiveCore
import AngelLiveDependencies
import ImageIO
import Kingfisher
import SharedAssets
import SwiftUI
import UIKit

enum PlayerChrome {
    static let controlSize: CGFloat = 44
    static let symbolFont: Font = .system(size: 18, weight: .semibold)

    static var inset: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 20 : 16
    }

    static func visibilityAnimation(_ visible: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        return visible ? .easeOut(duration: 0.22) : .easeIn(duration: 0.28)
    }

    @ViewBuilder
    static func avatarPlaceholder(for room: LiveModel, size: CGFloat, color: Color) -> some View {
        if room.isDirectStreamRoom {
            Image(systemName: PlatformIconProvider.directStreamSymbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        } else {
            KubaiLineIcon(.userRound, progress: 0, size: size, strokeWidth: 2.0, variant: .fill, color: color)
                .accessibilityHidden(true)
        }
    }
}

enum PlayerDetailChrome {
    static let inset: CGFloat = 16
    static let drawerMargin: CGFloat = 12
    static let pillHeight: CGFloat = 32
    static let pillFill = Color.primary.opacity(0.075)
    static var accent: Color { SharedAssets.Colors.appAccent }
}

struct PlayerDrawerHeader: View {
    let title: LocalizedStringKey
    let closeLabel: LocalizedStringKey
    var centersTitle = false
    let onClose: () -> Void

    var body: some View {
        let spacing: CGFloat = 8
        let heading = Text(title)
            .foregroundStyle(.white)
            .accessibilityAddTraits(.isHeader)
        HStack(alignment: .center, spacing: spacing) {
            if centersTitle {
                heading.font(.headline)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.leading, PlayerChrome.controlSize + spacing)
                    .accessibilitySortPriority(1)
            } else {
                heading.font(.title2.bold())
                Spacer(minLength: 0)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .playerDrawerGlass(in: Circle(), interactive: true)
                    .frame(width: PlayerChrome.controlSize, height: PlayerChrome.controlSize)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(closeLabel)
        }
        .padding(.horizontal, PlayerDetailChrome.inset)
    }
}

extension View {
    @ViewBuilder func playerDrawerGlass(in shape: some Shape, interactive: Bool) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                glassEffect(.regular.interactive(interactive).tint(.black.opacity(AppConstants.PlayerUI.Opacity.overlayStrong)), in: shape)
            } else {
                background(.ultraThinMaterial, in: shape)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct PlayerDrawerSurface: ViewModifier {
    @Environment(\.displayScale) private var displayScale
    let concentricMinimumRadius: CGFloat?

    func body(content: Content) -> some View {
        let hairline = 1 / displayScale
        if #available(iOS 26.0, *), let concentricMinimumRadius {
            let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(concentricMinimumRadius)), isUniform: true)
            surface(content, in: shape, border: shape.stroke(.white.opacity(0.12), lineWidth: hairline)
                .padding(hairline / 2))
        } else {
            let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
            surface(content, in: shape, border: shape.strokeBorder(.white.opacity(0.12), lineWidth: hairline))
        }
    }

    private func surface(_ content: Content, in shape: some Shape, border: some View) -> some View {
        content
            .padding(.top, concentricMinimumRadius == nil ? 10 : PlayerDetailChrome.inset)
            .frame(maxHeight: .infinity, alignment: .top)
            .clipShape(shape)
            .background {
                Color.clear.playerDrawerGlass(in: shape, interactive: false)
            }
            .overlay { border.allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
            .environment(\.colorScheme, .dark)
    }
}

extension View {
    func playerDrawerSurface(concentricMinimumRadius: CGFloat? = nil) -> some View {
        modifier(PlayerDrawerSurface(concentricMinimumRadius: concentricMinimumRadius))
    }

    func playerGlass(in shape: some Shape, interactive: Bool = true) -> some View {
        modifier(PlayerGlassModifier(glassShape: shape, interactive: interactive))
    }

    func playerCircularControl() -> some View {
        let diameter = PlayerChrome.controlSize
        let circle = Circle()
        return frame(width: diameter, height: diameter)
            .background {
                // Give the glass its own square surface and bound its rim to the circle.
                Color.clear
                    .frame(width: diameter, height: diameter)
                    .playerGlass(in: circle.size(width: diameter, height: diameter))
                    .clipShape(circle)
            }
    }

    func playerMediaText() -> some View {
        shadow(color: .black.opacity(0.85), radius: 3, y: 1)
    }
}

struct PlayerBackButton: View {
    @Environment(\.layoutDirection) private var layoutDirection

    // White glyph bounds in the 3× raster of the 18 pt semibold symbol.
    static let visibleGlyphWidth: CGFloat = 28.0 / 3.0

    var centersSymbol = false
    var label: LocalizedStringKey = "返回"
    var width = PlayerChrome.controlSize
    var symbolLeadingInset: CGFloat = 0
    let action: () -> Void

    var body: some View {
        // At 18 pt semibold, chevron.backward has 1 pt leading and 3 pt
        // trailing side bearings. Remove the leading bearing at the edge,
        // or shift by half their difference to center the visible glyph.
        let leadingBearing: CGFloat = 1
        let trailingBearing: CGFloat = 3
        let opticalShift = centersSymbol ? (trailingBearing - leadingBearing) / 2 : -leadingBearing

        Button(action: action) {
            Image(systemName: "chevron.backward")
                .font(PlayerChrome.symbolFont)
                .foregroundStyle(.white)
                .playerMediaText()
                .offset(x: layoutDirection == .leftToRight ? opticalShift : -opticalShift)
                .padding(.leading, symbolLeadingInset)
                .frame(width: width, height: PlayerChrome.controlSize,
                       alignment: centersSymbol ? .center : .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct PlayerTimeLabel: View {
    let time: Double

    var body: some View {
        Text(playerTime(time))
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .playerMediaText()
    }
}

func playerTime(_ time: Double) -> String {
    let seconds = Int(exactly: max(0, time).rounded(.down)) ?? 0
    if seconds >= 3_600 {
        return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}

private nonisolated struct PlayerThumbnailProcessor: ImageProcessor {
    let pixels: CGSize
    let fillsSlot: Bool
    var preservesAnimation = false

    var identifier: String {
        let kind = preservesAnimation ? "PlayerAvatar" : "PlayerThumbnail"
        return "\(kind)(\(pixels),fill:\(fillsSlot))"
    }

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> UIImage? {
        switch item {
        case .data(let data):
            // The downsampler reads only the first frame. Let AnimatedImageView scale GIF frames.
            if preservesAnimation, data.kf.imageFormat == .GIF {
                return DefaultImageProcessor.default.process(item: item, options: options)
            }
            let target = sourceSize(for: data).map(targetSize) ?? pixels
            let points = CGSize(width: target.width / options.scaleFactor, height: target.height / options.scaleFactor)
            return DownsamplingImageProcessor(size: points).process(item: item, options: options)
        case .image(let cached):
            if preservesAnimation, cached.kf.frameSource != nil || cached.images != nil { return cached }
            // On an original-cache hit the downsampler would first encode the entire UIImage as PNG.
            let frame = cached.images?.first ?? cached
            let source = CGSize(width: frame.size.width * frame.scale, height: frame.size.height * frame.scale)
            let target = targetSize(for: source)
            guard target != source else {
                // Bake EXIF orientation into the pixels before the thumbnail is stored as PNG.
                return frame.imageOrientation == .up ? frame : frame.kf.normalized
            }
            let points = CGSize(width: target.width / frame.scale, height: target.height / frame.scale)
            return frame.kf.resize(to: points)
        }
    }

    private func sourceSize(for data: Data) -> CGSize? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation)
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private func targetSize(for source: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return pixels }
        let longest = max(source.width, source.height)
        let widthLimit = pixels.width * (longest / source.width)
        let heightLimit = pixels.height * (longest / source.height)
        let limit = min(longest, ceil(fillsSlot ? max(widthLimit, heightLimit) : min(widthLimit, heightLimit)))
        // ImageIO takes one integral longest edge. Keep the cached frame's short edge proportional.
        return CGSize(width: max(1, (source.width / longest * limit).rounded()),
                      height: max(1, (source.height / longest * limit).rounded()))
    }
}

extension KFImage {
    static func playerThumbnail(
        url: URL?,
        size: CGSize,
        displayScale: CGFloat,
        fillsSlot: Bool,
        liveType: LiveType? = nil,
        pluginId: String? = nil
    ) -> KFImage {
        let pixels = CGSize(width: ceil(size.width * displayScale * 1.25),
                            height: ceil(size.height * displayScale * 1.25))
        // A first-frame read of a cached original must stay separate from animated avatar consumers.
        let baseKey = url.map { "app.player.thumbnail." + $0.cacheKey }
        let policy = liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
            ?? pluginId.flatMap(PlatformHostBehavior.imageLoadingPolicy(forPluginId:))
        let image = KFImage.pluginURL(url, cacheKey: baseKey, policy: policy)
        image.options.onlyLoadFirstFrame = true
        return image
            .setProcessor(PlayerThumbnailProcessor(pixels: pixels, fillsSlot: fillsSlot))
            .scaleFactor(displayScale)
            .serialize(by: FormatIndicatedCacheSerializer.png)
            .cacheOriginalImage()
            .visibleContentLoadingPolicy()
    }
}

extension KFAnimatedImage {
    func playerAvatar(diameter: CGFloat, displayScale: CGFloat) -> Self {
        let pixels = ceil(diameter * displayScale)
        return setProcessor(PlayerThumbnailProcessor(
            pixels: CGSize(width: pixels, height: pixels), fillsSlot: true, preservesAnimation: true
        ))
        .scaleFactor(displayScale)
        .visibleContentLoadingPolicy()
        .configure { view in
            view.framePreloadCount = 2
            view.needsPrescaling = true
        }
    }
}

struct PlayerRoomIdentity: View {
    @Environment(\.displayScale) private var displayScale
    let room: LiveModel

    var body: some View {
        HStack(spacing: 8) {
            let avatarURL = room.userHeadImg.isEmpty ? nil : URL(string: room.userHeadImg)
            KFImage.playerThumbnail(url: avatarURL, size: CGSize(width: 28, height: 28),
                                          displayScale: displayScale, fillsSlot: true, liveType: room.liveType)
                .placeholder {
                    PlayerChrome.avatarPlaceholder(for: room, size: 24, color: .white.opacity(0.7))
                }
                .resizable()
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                if !room.userName.isEmpty {
                    PlayerName(room.userName, font: .systemFont(ofSize: 15, weight: .semibold))
                }
                let title = room.isDirectStreamRoom
                    ? DirectStreamPlatformIdentity.displayName
                    : RoomTitleTranslationService.shared.displayTitle(for: room.roomTitle)
                if !title.isEmpty {
                    Text(verbatim: title)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .roomTitleTranslationTask(room.roomTitle, enabled: !room.isDirectStreamRoom)
    }
}

private struct PlayerGlassModifier<GlassShape: Shape>: ViewModifier {
    let glassShape: GlassShape
    let interactive: Bool

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                let glass = Glass.regular.tint(.black.opacity(0.45)).interactive(interactive)
                content.background {
                    Color.clear.glassEffect(glass, in: glassShape)
                }
            } else {
                content.background(.ultraThinMaterial, in: glassShape)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

struct PlayerGlassGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        // A glass container makes this single capsule refract its own labels.
        HStack(spacing: 0, content: content)
            .playerGlass(in: Capsule())
            .environment(\.colorScheme, .dark)
    }
}

struct PlayerDanmakuStatus: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: DanmakuConnectionStatus?
    let controlsVisible: Bool
    var controlBottomInset: CGFloat = 0

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let status {
                Text(status.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .playerGlass(in: Capsule(), interactive: false)
                    .padding(.bottom, controlsVisible ? 52 + controlBottomInset : 24)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: status != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}
