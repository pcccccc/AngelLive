import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

extension TVPosterLayout {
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
    @ViewBuilder let cover: (OnDemandPosterArtwork) -> Cover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        OnDemandPoster(room: room, progress: progress, showsSource: showsSource,
                       radius: TVLayout.roomCoverRadius, infoSpacing: TVPosterLayout.posterInfoSpacing,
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
