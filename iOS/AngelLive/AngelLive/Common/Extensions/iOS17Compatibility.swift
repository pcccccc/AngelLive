//
//  iOS17Compatibility.swift
//  AngelLive
//
//  iOS 17 兼容性修饰符
//

import SwiftUI

/// iOS 版本兼容的 presentationSizing 修饰符
struct WelcomePresentationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page.fitted(horizontal: true, vertical: false))
        } else {
            content
        }
    }
}
