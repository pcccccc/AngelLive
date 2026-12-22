import SwiftUI
import AngelLiveDependencies

struct TVRoomCardSkeleton: View {
    var fill: Color = Color.gray.opacity(0.3)
    var cardWidth: CGFloat = TVLayout.gridCardWidth
    var coverHeight: CGFloat?
    var cardHeight: CGFloat?

    var body: some View {
        let height = coverHeight ?? TVLayout.roomCoverHeight(for: cardWidth)
        VStack(alignment: .leading, spacing: TVLayout.roomInfoSpacing) {
            RoundedRectangle(cornerRadius: TVLayout.roomCoverRadius, style: .continuous)
                .fill(fill)
                .frame(width: cardWidth, height: height)

            HStack(spacing: TVLayout.roomAvatarSpacing) {
                Circle()
                    .fill(fill)
                    .frame(width: TVLayout.roomAvatarSize, height: TVLayout.roomAvatarSize)
                VStack(alignment: .leading, spacing: TVLayout.roomTitleSpacing) {
                    textLine(font: TVTypography.cardTitle, width: 160, height: 20)
                    textLine(font: TVTypography.cardMeta, width: 220, height: 15)
                }
            }
            .padding(.bottom, TVLayout.roomFocusOffset)
        }
        .frame(width: cardWidth, alignment: .leading)
        .frame(minHeight: cardHeight ?? (height + TVLayout.roomInfoHeight), alignment: .top)
        .accessibilityHidden(true)
    }

    /// 占位条居于真实文字的行框内，头像也按两行文字的总高度居中。
    private func textLine(font: Font, width: CGFloat, height: CGFloat) -> some View {
        Text("直播")
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: width, alignment: .leading)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(fill)
                    .frame(height: height)
            }
    }
}

struct TVRoomSkeletonGrid: View {
    var columns = Array(
        repeating: GridItem(.fixed(TVLayout.gridCardWidth), spacing: TVLayout.gridCardSpacing),
        count: TVLayout.gridColumns
    )
    var spacing: CGFloat = TVLayout.gridCardSpacing
    var cardWidth: CGFloat = TVLayout.gridCardWidth
    var coverHeight: CGFloat?
    var cardHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            skeletonGrid(fill: Color.gray.opacity(0.3))
            if !reduceMotion {
                skeletonGrid(fill: Color.white.opacity(0.35))
                    .shimmering()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载")
        .focusable(false)
    }

    private func skeletonGrid(fill: Color) -> some View {
        LazyVGrid(columns: columns, alignment: .center, spacing: spacing) {
            ForEach(0..<8, id: \.self) { _ in
                TVRoomCardSkeleton(fill: fill, cardWidth: cardWidth, coverHeight: coverHeight, cardHeight: cardHeight)
            }
        }
    }
}
