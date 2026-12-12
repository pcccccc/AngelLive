//
//  WelcomeView.swift
//  AngelLive
//
//  Created by pangchong on 11/7/25.
//

import SwiftUI
#if !os(macOS)
import SharedAssets
#else
import AppKit
#endif

public struct WelcomeView: View {
    public var onContinue: () -> Void
    private let usesResizableLayout: Bool

    public init(usesResizableLayout: Bool = false, onContinue: @escaping () -> Void) {
        self.usesResizableLayout = usesResizableLayout
        self.onContinue = onContinue
    }

    public var body: some View {
        WelcomePageView(
            tint: .accentColor,
            title: "欢迎使用 AngelLive",
            usesResizableLayout: usesResizableLayout
        ) {
            // App 图标
#if os(macOS)
            Image(nsImage: NSImage(named: "logoicon") ?? NSImage(named: "AppIcon") ?? NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 100, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 25))
#else
            Image("AppIcon")
                .resizable()
                .frame(width: 100, height: 100)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 25))
#endif
           
            
        } cards: {
            WelcomeCard(
                symbol: "tv.fill",
                title: "随心观看",
                subTitle: "观看自己喜欢的直播内容"
            )
            #if os(iOS)
            .icon(.tv, palette: .brandCoral)
            #endif
            WelcomeCard(
                symbol: "play.circle.fill",
                title: "流畅播放",
                subTitle: "采用先进的播放技术，提供高清流畅的观看体验"
            )
            #if os(iOS)
            .icon(.play, palette: .systemBlue)
            #endif
            WelcomeCard(
                symbol: "message.fill",
                title: "实时弹幕",
                subTitle: "支持弹幕展示，感受热烈的直播氛围"
            )
            #if os(iOS)
            .icon(.messageSquare, palette: .messageGreen)
            #endif
            WelcomeCard(
                symbol: "star.fill",
                title: "便捷收藏",
                subTitle: "通过iCloud轻松收藏喜欢的直播间，并同步到所有设备"
            )
            #if os(iOS)
            .icon(.heart, palette: .rosePink)
            #endif
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("开源、免费、请勿在任何平台购买此APP")
                    .font(.caption2)
                    .foregroundStyle(.gray)
            }
            .padding(.vertical, 15)
        } onContinue: {
            onContinue()
        }
    }
}

#Preview {
    WelcomeView(onContinue: {})
}
