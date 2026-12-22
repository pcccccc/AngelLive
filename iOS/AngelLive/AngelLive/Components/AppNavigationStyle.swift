import SwiftUI
import UIKit

/// Navigation-edge policy shared by SwiftUI and UIKit screens.
@MainActor
enum AppNavigationStyle {
    static func configure(_ scrollView: UIScrollView) {
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.style = .soft
        }
    }
}

extension View {
    @ViewBuilder
    func appNavigationStyle() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}
