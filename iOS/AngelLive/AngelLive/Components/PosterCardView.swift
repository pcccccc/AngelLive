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
    var cornerRadius: CGFloat?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        OnDemandPoster(room: room, progress: progress, showsSource: showsSource, loadsProgress: loadsProgress,
                       radius: cornerRadius ?? (compact ? 10 : 12),
                       twoLineMetadataBlockHeight: PosterGridMetrics.metadataHeight(compact: compact, traits: traits),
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
    var cornerRadius: CGFloat?

    var body: some View {
        PosterCardView(room: nil, compact: compact, cornerRadius: cornerRadius)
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

    @MainActor func skeletonRows(cornerRadius: CGFloat? = nil) -> some View {
        LazyVGrid(columns: gridItems, spacing: lineSpacing) {
            ForEach(0..<(columns * 2), id: \.self) { _ in
                PosterCardSkeleton(compact: compact, cornerRadius: cornerRadius)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .safeShimmering()
    }

    static func metadataHeight(compact: Bool, traits: UITraitCollection) -> CGFloat {
        let title = UIFont.preferredFont(forTextStyle: compact ? .caption1 : .subheadline, compatibleWith: traits)
        let subtitle = UIFont.preferredFont(forTextStyle: compact ? .caption2 : .caption1, compatibleWith: traits)
        return PosterCardMetrics.standard.metadataHeight(titleLineHeight: title.lineHeight, subtitleLineHeight: subtitle.lineHeight)
    }

    func itemSize(compatibleWith traits: UITraitCollection) -> CGSize {
        guard itemWidth > 0 else { return .zero }
        let captions = Self.metadataHeight(compact: compact, traits: traits)
        return CGSize(width: itemWidth, height: ceil(itemWidth / OnDemandListProfile.posterAspectRatio
                                                    + PosterCardMetrics.standard.infoSpacing + captions))
    }
}
