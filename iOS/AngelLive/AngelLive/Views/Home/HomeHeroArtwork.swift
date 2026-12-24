import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

enum HomeHeroLayout {
    static func cardHeight(for containerSize: CGSize) -> CGFloat {
        let preferredHeight = min(max(containerSize.width * 0.9, 336), 500)
        return min(preferredHeight, max(180, containerSize.height * 0.5))
    }
}

struct HomeHeroCard: View {
    let entry: HomeBannerEntry
    let layout: HomeHeroArtworkLayout
    let imageDecodeHeight: CGFloat
    let pageInset: CGFloat
    let cardSpacing: CGFloat
    let pageIndicatorReservedWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cardWidth: CGFloat { layout.viewportWidth }
    private var cardHeight: CGFloat { layout.cardHeight }

    var body: some View {
        let animatesReveal = !reduceMotion
        let stride = cardWidth + cardSpacing

        ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                let progress = pageProgress(for: proxy, pageInset: pageInset, pageStride: stride)
                artwork(imageOffset: layout.imageOffset(progress: progress, reduceMotion: reduceMotion))
            }
                .frame(width: cardWidth, height: layout.height)
                .frame(height: cardHeight, alignment: .bottom)
                .allowsHitTesting(false)

            layout.gradient
                .frame(height: cardHeight, alignment: .bottom)
                .allowsHitTesting(false)

            VStack {
                Spacer(minLength: 0)
                HomeHeroContent(
                    title: heroTitle,
                    originalRoomTitle: heroOriginalRoomTitle,
                    streamerName: streamerName,
                    pageIndicatorReservedWidth: pageIndicatorReservedWidth
                )
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, AppConstants.Spacing.xl)
            .padding(.bottom, AppConstants.Spacing.xxl)
            .frame(height: cardHeight)
            .visualEffect { content, proxy in
                let progress = abs(pageProgress(
                    for: proxy,
                    pageInset: pageInset,
                    pageStride: stride
                ))
                // Reveal the title near the end of the gesture. A
                // position-driven fade reverses immediately with the finger;
                // delayed tasks would keep running after a cancelled swipe.
                let fraction = animatesReveal ? max(0, 1 - progress / 0.36) : 1
                // Quintic fade and cubic settling give the text its own rhythm,
                // without a timer that could outlive an interrupted page turn.
                let opacity = fraction * fraction * fraction * (fraction * (6 * fraction - 15) + 10)
                let remaining = 1 - fraction
                return content
                    .opacity(opacity)
                    .offset(y: remaining * remaining * remaining * 10)
            }

        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
    }

    private func artwork(imageOffset: CGFloat) -> some View {
        let foreground = foregroundArtwork(imageOffset: imageOffset)
            .frame(width: cardWidth, height: layout.height)
        return ZStack {
            if layout.usesAtmosphere {
                HomeHeroAtmosphere(entry: entry, layout: layout, imageOffset: imageOffset)
                    .padding(.leading, -layout.safeAreaInsets.leading)
                    .padding(.trailing, -layout.safeAreaInsets.trailing)
                    .frame(width: cardWidth, height: layout.height)
                    .clipped()
            }

            if layout.hasHorizontalSafeArea {
                foreground.mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                            .frame(width: min(36, layout.safeAreaInsets.leading))
                        Color.white
                        LinearGradient(colors: [.white, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: min(36, layout.safeAreaInsets.trailing))
                    }
                }
            } else {
                foreground
            }
        }
    }

    @ViewBuilder
    private func foregroundArtwork(imageOffset: CGFloat) -> some View {
        let height = layout.height
        let cardWidth = layout.viewportWidth
        let image = layout.image(entry: entry, decodeHeight: imageDecodeHeight, reduceMotion: reduceMotion)
        if let naturalMediaWidth = layout.wideMediaWidth {
            let feather = min(32, (cardWidth - naturalMediaWidth) / 2)
            let fade = min(0.5, feather / max(1, naturalMediaWidth))
            image
                .mask {
                    LinearGradient(
                        stops: [.init(color: .clear, location: 0), .init(color: .white, location: fade),
                                .init(color: .white, location: 1 - fade), .init(color: .clear, location: 1)],
                        startPoint: .leading, endPoint: .trailing
                    )
                }
                .frame(width: cardWidth, height: height)
                .offset(x: imageOffset)
        } else {
            image.offset(x: imageOffset)
        }
    }

    private var heroTitle: String {
        if case .room(let room) = entry.banner.target,
           !room.roomTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return RoomTitleTranslationService.shared.displayTitle(for: room.roomTitle)
        }
        return entry.banner.title
    }

    private var heroOriginalRoomTitle: String? {
        guard case .room(let room) = entry.banner.target,
              !room.roomTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return room.roomTitle
    }

    private var streamerName: String? {
        guard case .room(let room) = entry.banner.target else { return nil }
        let value = room.userName.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var heroSubtitle: String? {
        let value = entry.banner.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private var accessibilityDescription: String {
        if let streamerName {
            return "\(heroTitle)，主播 \(streamerName)"
        }
        return [heroTitle, heroSubtitle]
            .compactMap { $0 }
            .joined(separator: "，")
    }

    nonisolated private func pageProgress(
        for proxy: GeometryProxy,
        pageInset: CGFloat,
        pageStride: CGFloat
    ) -> CGFloat {
        let pageMinX = proxy.frame(
            in: .scrollView(axis: .horizontal)
        ).minX - pageInset
        return min(
            max(pageMinX / max(pageStride, 1), -1),
            1
        )
    }
}

struct HomeHeroArtworkLayout {
    let viewportWidth: CGFloat
    let cardHeight: CGFloat
    let safeAreaInsets: EdgeInsets
    let isRegular: Bool
    var overscrollPull: CGFloat = 0

    var topExtension: CGFloat { safeAreaInsets.top + max(0, overscrollPull) }
    var height: CGFloat { cardHeight + topExtension }
    var backdropWidth: CGFloat { viewportWidth + safeAreaInsets.leading + safeAreaInsets.trailing }
    var wideMediaWidth: CGFloat? {
        let width = height * (16.0 / 9.0)
        return isRegular && width < viewportWidth ? width : nil
    }
    var hasHorizontalSafeArea: Bool {
        safeAreaInsets.leading > 0 || safeAreaInsets.trailing > 0
    }
    var usesAtmosphere: Bool {
        wideMediaWidth != nil || hasHorizontalSafeArea
    }

    func imageScale(reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 1 : (wideMediaWidth == nil ? 1.1 : 1.03)
    }

    func imageOffset(progress: CGFloat, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 0 }
        if let wideMediaWidth {
            let feather = min(32, (viewportWidth - wideMediaWidth) / 2)
            return -progress * min(feather, wideMediaWidth * 0.015)
        }
        let distance = abs(progress)
        let eased = distance * distance * (3 - 2 * distance)
        return ((progress < 0 ? -eased : eased) * 0.18 - progress) * viewportWidth
    }

    @MainActor func image(entry: HomeBannerEntry, decodeHeight: CGFloat, reduceMotion: Bool) -> some View {
        let width = wideMediaWidth ?? viewportWidth
        let scale = imageScale(reduceMotion: reduceMotion)
        return HomeHeroRemoteImage(
            url: entry.preferredHeroImageURL,
            fallbackURL: entry.fallbackHeroImageURL,
            liveType: entry.liveType,
            targetSize: CGSize(width: viewportWidth, height: decodeHeight),
            presentationScale: scale
        )
        .frame(width: width, height: height)
        .scaleEffect(scale)
        .frame(width: width, height: height)
    }

    @MainActor var gradient: some View {
        // 与 Angel Halo 方案 A 连续拉距区间 [6pt, 78pt] 真零渐显同步，顶幕暗化绝不突兀闪现。
        let normalizedPull = min(max((Double(overscrollPull) - 6.0) / 72.0, 0), 1)
        let alphaCurve = normalizedPull <= 0 ? 0 : {
            let t = min(max(normalizedPull / 0.26, 0), 1)
            return t * t * (3.0 - 2.0 * t)
        }()
        let pullMix = alphaCurve * (0.35 + 0.65 * normalizedPull)
        let shadeOpacity = 0.28 + 0.24 * pullMix
        return VStack(spacing: 0) {
            Color.black.opacity(shadeOpacity).frame(height: topExtension)
            HomeHeroGradient(topShadeOpacity: shadeOpacity).frame(height: cardHeight)
        }
    }
}

private struct HomeHeroAtmosphere: View {
    let entry: HomeBannerEntry
    let layout: HomeHeroArtworkLayout
    var imageOffset: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let scale = layout.imageScale(reduceMotion: reduceMotion)
        let overscan = layout.backdropWidth * (scale - 1) / 2
        // Cache a small, blurred copy of the same artwork. Dragging only moves
        // the finished image within its overscan, keeping both edges covered.
        KFImage.pluginURL(entry.preferredHeroImageURL, liveType: entry.liveType)
            .visibleContentLoadingPolicy()
            .setProcessor(
                DownsamplingImageProcessor(size: CGSize(width: 96, height: 54))
                    |> BlurImageProcessor(blurRadius: 3)
            )
            .scaleFactor(displayScale)
            .pluginAlternativeSources(entry.fallbackHeroImageURL.map { [$0] } ?? [], liveType: entry.liveType)
            .placeholder { HomeHeroImageSkeleton(isLoading: false) }
            .fade(duration: 0.2)
            .resizable()
            .scaledToFill()
            .frame(width: layout.backdropWidth, height: layout.height)
            .scaleEffect(scale)
            .offset(x: min(max(imageOffset, -overscan), overscan))
            .clipped()
    }
}

struct HomeHeroBackdrop: View {
    let entry: HomeBannerEntry
    let layout: HomeHeroArtworkLayout
    let imageDecodeHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if layout.usesAtmosphere {
                HomeHeroAtmosphere(entry: entry, layout: layout)
            } else {
                layout.image(entry: entry, decodeHeight: imageDecodeHeight, reduceMotion: reduceMotion)
                    .clipped()
            }
            layout.gradient
        }
        .frame(width: layout.backdropWidth, height: layout.height)
    }
}

private struct HomeHeroGradient: View {
    var topShadeOpacity: Double = 0.28

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Color.black.opacity(topShadeOpacity), location: 0),
                .init(color: .clear, location: 0.34),
                .init(color: .clear, location: 0.54),
                .init(color: AppConstants.Colors.primaryBackground.opacity(0.12), location: 0.60),
                .init(color: AppConstants.Colors.primaryBackground.opacity(0.58), location: 0.73),
                .init(color: AppConstants.Colors.primaryBackground.opacity(0.94), location: 0.86),
                .init(color: AppConstants.Colors.primaryBackground, location: 0.96),
                .init(color: AppConstants.Colors.primaryBackground, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private extension HomeBannerEntry {
    /// Room feeds often expose a full-resolution live cover while their
    /// promotional banner field is only a small web thumbnail. Prefer the room
    /// cover and retain the promotional artwork as a network fallback.
    var preferredHeroImageURL: URL? {
        guard case .room(let room) = banner.target,
              !room.roomCover.isEmpty,
              let roomCoverURL = URL(string: room.roomCover)
        else {
            return banner.imageURL
        }

        return roomCoverURL
    }

    var fallbackHeroImageURL: URL? {
        guard preferredHeroImageURL != banner.imageURL else { return nil }
        return banner.imageURL
    }
}

private struct HomeHeroContent: View {
    let title: String
    let originalRoomTitle: String?
    let streamerName: String?
    let pageIndicatorReservedWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let originalRoomTitle {
                    TranslatedRoomTitle(originalRoomTitle)
                } else {
                    Text(title)
                }
            }
                .font(.title2.weight(.bold))
                .foregroundStyle(AppConstants.Colors.primaryText)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .minimumScaleFactor(0.82)

            if let streamerName {
                Text(streamerName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppConstants.Colors.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.trailing, pageIndicatorReservedWidth)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HomeHeroRemoteImage: View {
    let url: URL?
    let fallbackURL: URL?
    let liveType: LiveType
    let targetSize: CGSize
    let presentationScale: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var imageFailed = false

    /// Kingfisher's downsampler uses the largest requested dimension. Banner
    /// sources are normally 16:9, while the immersive hero is much taller, so
    /// size the decode for the vertical crop instead of just the view width.
    /// The extra presentation scale preserves detail during parallax overscan.
    private var downsamplingSize: CGSize {
        let expectedLandscapeAspectRatio: CGFloat = 16 / 9
        let requiredSourceWidth = targetSize.height
            * expectedLandscapeAspectRatio
            * presentationScale
        let requiredDimension = max(
            targetSize.width * presentationScale,
            requiredSourceWidth
        )

        // Bound the longest physical edge across all three carousel pages.
        let maximumPointDimension = min(requiredDimension, 2_048 / displayScale)
        return CGSize(width: maximumPointDimension, height: maximumPointDimension)
    }

    var body: some View {
        if let url {
            KFImage.pluginURL(url, liveType: liveType)
                .visibleContentLoadingPolicy()
                .setProcessor(DownsamplingImageProcessor(size: downsamplingSize))
                .scaleFactor(displayScale)
                .cacheOriginalImage()
                .pluginAlternativeSources(fallbackURL.map { [$0] } ?? [], liveType: liveType)
                .onFailure { _ in imageFailed = true }
                .onSuccess { _ in imageFailed = false }
                .placeholder { placeholder }
                .fade(duration: 0.2)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .onChange(of: url) { _, _ in imageFailed = false }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        HomeHeroImageSkeleton(isLoading: url != nil && !imageFailed)
    }
}

private struct HomeHeroImageSkeleton: View {
    var isLoading = true

    var body: some View {
        Rectangle()
            .fill(AppConstants.Colors.secondaryBackground)
            .overlay {
                LinearGradient(
                    colors: [
                        Color.secondary.opacity(0.05),
                        Color.secondary.opacity(0.14),
                        Color.secondary.opacity(0.05)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .safeShimmering(
                    active: isLoading,
                    duration: 1.8,
                    delay: 0
                )
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.55),
                        .init(color: AppConstants.Colors.primaryBackground.opacity(0.7), location: 0.84),
                        .init(color: AppConstants.Colors.primaryBackground, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

struct HomeHeroLoadingCard: View {
    let containerSize: CGSize

    private var viewportWidth: CGFloat {
        containerSize.width
    }

    private var cardHeight: CGFloat {
        HomeHeroLayout.cardHeight(for: containerSize)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HomeHeroImageSkeleton()

            HStack(alignment: .bottom, spacing: 20) {
                VStack(alignment: .leading, spacing: 9) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.secondary.opacity(0.18))
                        .frame(width: min(viewportWidth * 0.52, 260), height: 22)

                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.secondary.opacity(0.14))
                        .frame(width: min(viewportWidth * 0.34, 150), height: 16)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { index in
                        Capsule()
                            .fill(Color.secondary.opacity(index == 0 ? 0.24 : 0.12))
                            .frame(width: index == 0 ? 18 : 6, height: 6)
                    }
                }
                .padding(.bottom, 5)
            }
            .padding(.horizontal, AppConstants.Spacing.xl)
            .padding(.bottom, AppConstants.Spacing.xxl)
            .safeShimmering()
        }
        .frame(width: viewportWidth, height: cardHeight)
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在恢复首页内容")
    }
}
