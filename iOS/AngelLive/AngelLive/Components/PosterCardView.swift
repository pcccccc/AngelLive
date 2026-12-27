import AngelLiveCore
import AngelLiveDependencies
import SwiftUI
import UIKit

struct PosterCardView: View {
    let room: LiveModel?
    let compact: Bool
    var namespace: Namespace.ID?
    var transitionSourceID: String?
    var showsSource = false
    var progress: OnDemandFavoriteProgressSummary?
    var loadsProgress = true

    var body: some View {
        OnDemandPoster(room: room, progress: progress, showsSource: showsSource, loadsProgress: loadsProgress,
                       radius: compact ? 10 : 12, infoSpacing: compact ? 6 : 8,
                       titleFont: (compact ? Font.caption : .subheadline).weight(.semibold),
                       subtitleFont: compact ? .caption2 : .caption) { artwork in
            artwork.background {
                if #available(iOS 18.0, *), let room, let namespace {
                    RoomPlayerZoomSource(id: transitionSourceID ?? room.id, namespace: namespace)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct PosterCardSkeleton: View {
    let compact: Bool

    var body: some View {
        PosterCardView(room: nil, compact: compact)
            .accessibilityHidden(true)
    }
}

struct PosterGridEnvironment: DynamicProperty {
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize

    @MainActor func metrics(in width: CGFloat) -> PosterGridMetrics {
        PosterGridMetrics(
            containerWidth: width, isPad: AppConstants.Device.isIPad, isLandscape: vertical == .compact,
            density: PlatformAppearanceStore.shared.liveRoomDensity(for: horizontal == .regular ? .pad : .phone),
            isAccessibilityCategory: typeSize.isAccessibilitySize
        )
    }
}

extension PosterGridMetrics {
    var gridItems: [GridItem] {
        Array(repeating: GridItem(.fixed(itemWidth), spacing: interitemSpacing, alignment: .top), count: columns)
    }

    @MainActor var skeletonRows: some View {
        LazyVGrid(columns: gridItems, spacing: lineSpacing) {
            ForEach(0..<(columns * 2), id: \.self) { _ in
                PosterCardSkeleton(compact: compact)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .safeShimmering()
    }

    func itemSize(compatibleWith traits: UITraitCollection) -> CGSize {
        guard itemWidth > 0 else { return .zero }
        let title = UIFont.preferredFont(forTextStyle: compact ? .caption1 : .subheadline, compatibleWith: traits)
        let subtitle = UIFont.preferredFont(forTextStyle: compact ? .caption2 : .caption1, compatibleWith: traits)
        let captions = 2 * ceil(title.lineHeight) + 2 + ceil(subtitle.lineHeight)
        return CGSize(width: itemWidth, height: ceil(itemWidth / OnDemandListProfile.posterAspectRatio
                                                    + (compact ? 6 : 8) + captions))
    }
}
