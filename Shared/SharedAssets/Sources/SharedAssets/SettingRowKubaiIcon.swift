import KubaiIcons
import SwiftUI

public struct SettingRowKubaiIcon: View {
    private enum PaletteSource {
        case tone(AngelLiveEmptyIconTone)
        case setting(AngelLiveSettingIconPalette)

        func resolve(in scheme: ColorScheme, icon: KubaiIconName) -> AngelLiveKubaiPalette {
            switch self {
            case .tone(let tone): tone.palette(in: scheme, icon: icon)
            case .setting(let palette): palette.resolve(in: scheme)
            }
        }
    }

    private let name: KubaiIconName
    private let paletteSource: PaletteSource
    private let size: CGFloat
    private let frameWidth: CGFloat
    private let isActive: Bool?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ name: KubaiIconName, tone: AngelLiveEmptyIconTone = .accent, size: CGFloat = 22,
                frameWidth: CGFloat = 28, isActive: Bool? = nil) {
        self.init(name, source: .tone(tone), size: size, frameWidth: frameWidth, isActive: isActive)
    }

    public init(_ name: KubaiIconName, palette: AngelLiveSettingIconPalette, size: CGFloat = 22,
                frameWidth: CGFloat = 28, isActive: Bool? = nil) {
        self.init(name, source: .setting(palette), size: size, frameWidth: frameWidth, isActive: isActive)
    }

    private init(_ name: KubaiIconName, source: PaletteSource, size: CGFloat, frameWidth: CGFloat, isActive: Bool?) {
        self.name = name
        self.paletteSource = source
        self.size = size
        self.frameWidth = frameWidth
        self.isActive = isActive
    }

    public var body: some View {
        let palette = paletteSource.resolve(in: colorScheme, icon: name)
        return Group {
            if reduceMotion {
                KubaiIcon(name, progress: 0, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge))
            } else if let isActive {
                KubaiIcon(name, isActive: isActive, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge))
            } else {
                #if os(macOS)
                KubaiIcon(name, isOn: false, size: size, color: palette.color, variant: .color, badge: .custom(palette.badge))
                #else
                KubaiIcon(name, progress: 0, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge))
                #endif
            }
        }
        .frame(width: frameWidth, height: max(size, 24), alignment: .center)
        .accessibilityHidden(true)
    }
}
