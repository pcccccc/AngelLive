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
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            // 主分类导航骨架
            if !usesPosters { mainCategorySkeletonView }

            // 二级分类分段控制器骨架
            subCategorySkeletonView

            // 房间列表骨架
            GeometryReader { geometry in
                roomListSkeletonView(geometry: geometry)
            }
        }
        .background(AppConstants.Colors.primaryBackground)
    }

    // MARK: - 主分类导航骨架

    private var mainCategorySkeletonView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { _ in
                    Capsule()
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 80, height: 36)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .frame(height: MainCategoryStyle.height)
        .background(AppConstants.Colors.primaryBackground)
    }

    // MARK: - 二级分类分段控制器骨架

    private var subCategorySkeletonView: some View {
        HStack(spacing: 20) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: 60, height: 20)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: 50) // 与 SubCategoryViewController 的分段控件同高
        .background(AppConstants.Colors.primaryBackground)
    }

    // MARK: - 房间列表骨架

    @ViewBuilder
    private func roomListSkeletonView(geometry: GeometryProxy) -> some View {
        let traits = UITraitCollection {
            $0.verticalSizeClass = UIUserInterfaceSizeClass(verticalSizeClass)
            $0.horizontalSizeClass = UIUserInterfaceSizeClass(horizontalSizeClass)
            $0.preferredContentSizeCategory = UIContentSizeCategory(dynamicTypeSize)
        }
        let metrics = LiveRoomGridMetrics(containerWidth: geometry.size.width, traitCollection: traits, usesPosters: usesPosters)
        if metrics.itemWidth > 0 {
            metrics.skeletonGrid(compatibleWith: traits)
        }
    }
}

#Preview {
    PlatformDetailSkeletonView()
}
