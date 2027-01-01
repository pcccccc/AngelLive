import SwiftUI
import UIKit
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

struct LiveRoomDensityToolbarMenu: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let densityIdiom: PlatformDeviceIdiom = horizontalSizeClass == .regular ? .pad : .phone
        let store = PlatformAppearanceStore.shared
        let densityBinding = Binding(
            get: { store.liveRoomDensity(for: densityIdiom) },
            set: { store.updateLiveRoomDensity($0, for: densityIdiom) }
        )

        Menu {
            Picker("卡片尺寸", selection: densityBinding) {
                Label("舒展", systemImage: "rectangle.grid.1x2").tag(PlatformGridDensity.comfortable)
                Label("标准", systemImage: "square.grid.2x2").tag(PlatformGridDensity.standard)
                Label("紧凑", systemImage: "square.grid.3x2").tag(PlatformGridDensity.compact)
            }
        } label: {
            Label {
                Text("卡片尺寸")
            } icon: {
                KubaiMenuTemplateImages.shared.image(.layoutGrid, displayScale: displayScale)
            }
        }
        .accessibilityLabel("卡片尺寸")
        .accessibilityValue(Text(store.liveRoomDensity(for: densityIdiom).appearanceTitle))
        .accessibilityIdentifier("liveroom.density.menu")
    }
}

extension AppConstants.AspectRatio {
    static func cardTitleFont(compact: Bool, dynamicTypeSize: DynamicTypeSize) -> Font {
        if compact { return .caption.weight(.semibold) }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return Font(cardTitleFont(compatibleWith: traits))
    }

    static func cardHeight(width: CGFloat, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return cardHeight(width: width, traitCollection: traits)
    }
}
