//
//  PlatformDetailSkeletonView.swift
//  AngelLive
//
//  Created by pangchong on 10/23/25.
//

import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDependencies

/// 平台详情页的骨架屏视图
struct PlatformDetailSkeletonView: View {
    var usesPosters = false
    var isPlaylist = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let margin = PosterGridMetrics.pageMargin(for: geometry.size.width)
            VStack(spacing: 0) {
                if !usesPosters { mainCategorySkeletonView(margin: margin) }
                subCategorySkeletonView(margin: margin)
                roomListSkeletonView(geometry: geometry)
            }
        }
        .background(AppConstants.Colors.primaryBackground)
    }

    // MARK: - 主分类导航骨架

    private func mainCategorySkeletonView(margin: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CategoryBarMetrics.itemSpacing) {
                ForEach(0..<4, id: \.self) { _ in
                    Capsule()
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 80, height: 20)
                }
            }
            .padding(.horizontal, margin)
            .padding(.vertical, 10)
        }
        .frame(height: MainCategoryStyle.height)
        .background(AppConstants.Colors.primaryBackground)
    }

    // MARK: - 二级分类分段控制器骨架

    private func subCategorySkeletonView(margin: CGFloat) -> some View {
        HStack(spacing: CategoryBarMetrics.itemSpacing) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: 60, height: 20)
            }
            Spacer()
        }
        .padding(.horizontal, margin)
        .frame(height: MainCategoryStyle.height)
        .background(AppConstants.Colors.primaryBackground)
    }

    // MARK: - 房间列表骨架

    @ViewBuilder
    private func roomListSkeletonView(geometry: GeometryProxy) -> some View {
        let traits = UITraitCollection {
            $0.displayScale = displayScale
            $0.verticalSizeClass = UIUserInterfaceSizeClass(verticalSizeClass)
            $0.horizontalSizeClass = UIUserInterfaceSizeClass(horizontalSizeClass)
            $0.preferredContentSizeCategory = UIContentSizeCategory(dynamicTypeSize)
        }
        let metrics = LiveRoomGridMetrics(containerWidth: geometry.size.width, traitCollection: traits,
                                          usesPosters: usesPosters, isPlaylist: isPlaylist)
        if metrics.itemWidth > 0 {
            metrics.skeletonGrid(compatibleWith: traits)
        }
    }
}

#Preview {
    PlatformDetailSkeletonView()
}
