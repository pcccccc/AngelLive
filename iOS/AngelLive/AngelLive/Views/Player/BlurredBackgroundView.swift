//
//  BlurredBackgroundView.swift
//  AngelLive
//
//  Created by pangchong on 10/23/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

/// 模糊背景视图（使用主播头像）
struct BlurredBackgroundView: View {
    let imageURL: String
    var liveType: LiveType? = nil

    var body: some View {
        GeometryReader { geometry in
            // 主播头像模糊背景
            let url = imageURL.isEmpty ? nil : URL(string: imageURL)
            KFImage.downsampled(url, size: CGSize(width: 96, height: 96), displayScale: 1, liveType: liveType)
                .appendProcessor(BlurImageProcessor(blurRadius: 18))
                .serialize(by: FormatIndicatedCacheSerializer.png)
                .placeholder {
                    // 加载失败兜底：placeholder 图叠加渐变色，避免黑屏
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color.purple.opacity(0.3),
                                Color.blue.opacity(0.3),
                                Color.pink.opacity(0.3)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image("placeholder")
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .opacity(0.5)
                    }
                }
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(1.2) // 放大避免边缘问题
                .overlay {
                    Color.black.opacity(0.7)
                        .blendMode(.darken)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                // The fill, blur and scale can otherwise spill past the moving player edge.
                .clipped()
        }
        .background(.black)
    }
}

#Preview {
    BlurredBackgroundView(imageURL: "")
}
