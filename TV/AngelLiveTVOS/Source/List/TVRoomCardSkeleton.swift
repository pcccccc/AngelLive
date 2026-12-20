import SwiftUI
import AngelLiveDependencies

struct TVRoomCardSkeleton: View {
    @Environment(\.usesFullUI) private var usesFullUI
    var fill: Color = Color.gray.opacity(0.3)
    var cardWidth: CGFloat = TVFullUILayout.gridCardWidth
    var coverHeight: CGFloat?
    var cardHeight: CGFloat?

    var body: some View {
        if usesFullUI {
            let height = coverHeight ?? TVFullUILayout.roomCoverHeight(for: cardWidth)
            VStack(alignment: .leading, spacing: TVFullUILayout.roomInfoSpacing) {
                RoundedRectangle(cornerRadius: TVFullUILayout.roomCoverRadius, style: .continuous)
                    .fill(fill)
                    .frame(width: cardWidth, height: height)

                HStack(spacing: TVFullUILayout.roomAvatarSpacing) {
                    Circle()
                        .fill(fill)
                        .frame(width: TVFullUILayout.roomAvatarSize, height: TVFullUILayout.roomAvatarSize)
                    VStack(alignment: .leading, spacing: TVFullUILayout.roomTitleSpacing) {
                        textLine(font: TVFullUIType.cardTitle, width: 160, height: 20)
                        textLine(font: TVFullUIType.cardMeta, width: 220, height: 15)
                    }
                }
                .padding(.bottom, TVFullUILayout.roomFocusOffset)
            }
            .frame(width: cardWidth, alignment: .leading)
            .frame(minHeight: cardHeight ?? (height + TVFullUILayout.roomInfoHeight), alignment: .top)
            .accessibilityHidden(true)
        } else {
            legacyCard
        }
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

    private var legacyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 12)
                .fill(fill)
                .frame(width: 370, height: 210)

            HStack(spacing: 12) {
                Circle()
                    .fill(fill)
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(fill)
                        .frame(width: 160, height: 20)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(fill)
                        .frame(width: 220, height: 15)
                }
            }
        }
        .padding(.top, 8)
        .frame(width: 370, height: 280, alignment: .top)
        .accessibilityHidden(true)
    }
}

struct TVRoomSkeletonGrid: View {
    var columns = Array(
        repeating: GridItem(.fixed(TVFullUILayout.gridCardWidth), spacing: TVFullUILayout.gridCardSpacing),
        count: TVFullUILayout.gridColumns
    )
    var spacing: CGFloat = TVFullUILayout.gridCardSpacing
    var cardWidth: CGFloat = TVFullUILayout.gridCardWidth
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
