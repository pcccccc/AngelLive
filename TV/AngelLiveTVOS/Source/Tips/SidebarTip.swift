//
//  SidebarTip.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2024/12/11.
//

import SwiftUI
import TipKit

struct SidebarTip: Tip {
    var title: Text {
        Text("呼出分类菜单")
    }

    var message: Text? {
        Text("在第一列按左键或向左轻扫可打开分类菜单")
    }

    var image: Image? {
        Image(systemName: "sidebar.left")
            .symbolRenderingMode(.hierarchical)
    }

    var options: [TipOption] {
        // 最多显示 1 次
        MaxDisplayCount(1)
    }

    /// FullUI 用非交互提示，避免系统气泡抢占遥控器焦点。
    @MainActor var inlineHint: some View {
        HStack(spacing: 10) {
            image.accessibilityHidden(true)
            message
                .fixedSize(horizontal: false, vertical: true)
                .tvReadableCopy(maxWidth: nil)
        }
        .font(TVFullUIType.cardMeta)
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(.black.opacity(0.58), in: Capsule())
        .allowsHitTesting(false)
        .onAppear { invalidate(reason: .displayCountExceeded) }
    }
}
