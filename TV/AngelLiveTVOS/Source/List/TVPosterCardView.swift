import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

extension View {
    /// 允许首行焦点占用标题下方的间距和两侧安全区，同时挡住向上滚过标题的卡片。
    @ViewBuilder
    func tvCardScrollBounds(belowHeader: Bool, topSpacing: CGFloat = 0) -> some View {
        if belowHeader {
            padding(.top, topSpacing)
                .mask { Rectangle().padding(.horizontal, -TVLayout.horizontalSafeArea) }
        } else {
            self
        }
    }
}

extension TVPosterLayout {
    static let metadataHeight = PosterCardMetrics.television.metadataHeight(
        titleLineHeight: UIFont.systemFont(ofSize: TVTypography.cardTitleSize, weight: .semibold).lineHeight,
        subtitleLineHeight: UIFont.systemFont(ofSize: TVTypography.cardMetaSize, weight: .medium).lineHeight
    )

    static func columns(width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.fixed(width), spacing: posterCardSpacing, alignment: .topLeading),
              count: posterGridColumns)
    }
}

/// 焦点只落在封面按钮，信息区单独预留聚焦位移，骨架共享同一行框。
struct TVPosterCardView<Cover: View>: View {
    let room: LiveModel?
    let width: CGFloat
    var isFocused = false
    var showsSource = false
    var progress: OnDemandFavoriteProgressSummary?
    var loadsProgress = true
    @ViewBuilder let cover: (OnDemandPosterArtwork) -> Cover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnDemandPoster(room: room, progress: progress, showsSource: showsSource, loadsProgress: loadsProgress,
                       radius: TVLayout.roomCoverRadius, metrics: .television,
                       twoLineMetadataBlockHeight: TVPosterLayout.metadataHeight,
                       titleFont: TVTypography.cardTitle, subtitleFont: TVTypography.cardMeta,
                       focusOffset: isFocused && !reduceMotion ? TVPosterLayout.posterFocusOffset : 0,
                       cover: cover)
            .frame(width: width)
            .padding(.bottom, TVPosterLayout.posterFocusOffset)
            .animation(reduceMotion ? nil : .smooth, value: isFocused)
    }
}

struct TVPosterSkeleton: View {
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LazyVGrid(columns: TVPosterLayout.columns(width: width), spacing: TVPosterLayout.posterRowSpacing) {
            ForEach(0..<(TVPosterLayout.posterGridColumns * 2), id: \.self) { _ in
                TVPosterCardView(room: nil, width: width) { $0 }
            }
        }
        .shimmering(active: !reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载")
        .focusable(false)
    }
}
