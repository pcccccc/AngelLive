import AngelLiveDependencies
import SwiftUI

extension View {
    func fullUIShimmering(
        active: Bool = true,
        duration: TimeInterval = 1.5,
        delay: TimeInterval = 0.25,
        bandSize: CGFloat = 0.3
    ) -> some View {
        shimmering(active: active, duration: duration, delay: delay, bandSize: bandSize)
    }
}
