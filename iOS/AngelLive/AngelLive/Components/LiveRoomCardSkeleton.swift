//
//  LiveRoomCardSkeleton.swift
//  AngelLive
//
//  Created by pangchong on 10/20/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct LiveRoomCardSkeleton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let width: CGFloat
    var shimmers: Bool

    init(width: CGFloat = 280, shimmers: Bool = true) {
        self.width = max(width, 0)
        self.shimmers = shimmers
    }

    var body: some View {
        let isCompactLayout = width < AppConstants.AspectRatio.compactCardWidthThreshold
        VStack(alignment: .leading, spacing: isCompactLayout ? 6 : 8) {
            // 封面图骨架（与 LiveRoomCard 保持一致的比例）
            Rectangle()
                .fill(Color.gray.opacity(0.3))
                .aspectRatio(AppConstants.AspectRatio.pic, contentMode: .fit)
                .clipShape(RoundedRectangle(
                    cornerRadius: isCompactLayout ? 10 : AppConstants.CornerRadius.lg,
                    style: .continuous
                ))

            // 主播信息骨架
            HStack(spacing: 8) {
                if !isCompactLayout {
                    Circle()
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 32, height: 32)
                }

                VStack(alignment: .leading, spacing: 2) {
                    textPlaceholder(
                        width: min(width * 0.6, 180),
                        font: isCompactLayout ? .caption.weight(.semibold) : .subheadline.bold()
                    )
                    textPlaceholder(width: min(width * 0.4, 120), font: isCompactLayout ? .caption2 : .caption)
                }
            }
        }
        .frame(
            width: width,
            height: AppConstants.AspectRatio.cardHeight(width: width, dynamicTypeSize: dynamicTypeSize),
            alignment: .topLeading
        )
        .safeShimmering(active: shimmers)
    }

    /// 由实际文字样式决定占位条的行高，随动态字体同步变化。
    private func textPlaceholder(width: CGFloat, font: Font) -> some View {
        Text(verbatim: " ")
            .font(font)
            .frame(width: width)
            .background(Color.gray.opacity(0.3), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
    }
}

/// UIKit 房间列表的骨架网格。列数、卡片尺寸和间距由调用方按真实 cell 传入。
struct RoomListSkeletonGrid: View {
    var posterCompact: Bool? = nil
    let cardSize: CGSize
    let columns: Int
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat
    let horizontalPadding: CGFloat

    var body: some View {
        let columnCount = max(columns, 1)
        ScrollView {
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(cardSize.width), spacing: horizontalSpacing),
                    count: columnCount
                ),
                spacing: verticalSpacing
            ) {
                ForEach(0..<columnCount * 3, id: \.self) { _ in
                    Group {
                        if let posterCompact {
                            PosterCardSkeleton(compact: posterCompact)
                        } else {
                            LiveRoomCardSkeleton(width: cardSize.width, shimmers: false)
                        }
                    }
                    .frame(width: cardSize.width, height: cardSize.height, alignment: .top)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.top, posterCompact == nil ? AppConstants.Spacing.xl : CategoryBarMetrics.gridTopInset)
            .padding(.bottom, AppConstants.Spacing.xl)
        }
        .safeShimmering()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载")
    }
}

#Preview {
    LiveRoomCardSkeleton()
}
