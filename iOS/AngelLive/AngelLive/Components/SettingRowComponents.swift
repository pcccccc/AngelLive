import SharedAssets
import SwiftUI

enum IOSSettingRowMetrics {
    static let iconSize: CGFloat = 24
    static let iconFrameWidth: CGFloat = 24
    static let iconToTitleSpacing: CGFloat = 14
    static var leadingOpticalOffset: CGFloat {
        if #available(iOS 26.0, *) { return -6 }
        return -2
    }
}

struct SettingRowIcon: View {
    let icon: KubaiIconName
    let palette: AngelLiveSettingIconPalette

    init(_ icon: KubaiIconName, palette: AngelLiveSettingIconPalette) {
        self.icon = icon
        self.palette = palette
    }

    var body: some View {
        SettingRowKubaiIcon(icon, palette: palette, size: IOSSettingRowMetrics.iconSize,
                                  frameWidth: IOSSettingRowMetrics.iconFrameWidth)
            .padding(.leading, IOSSettingRowMetrics.leadingOpticalOffset)
    }
}

struct SettingRowLabel: View {
    private let title: Text
    private let icon: KubaiIconName
    private let palette: AngelLiveSettingIconPalette

    init(_ title: LocalizedStringKey, icon: KubaiIconName, palette: AngelLiveSettingIconPalette) {
        self.title = Text(title)
        self.icon = icon
        self.palette = palette
    }

    init(verbatim title: String, icon: KubaiIconName, palette: AngelLiveSettingIconPalette) {
        self.title = Text(verbatim: title)
        self.icon = icon
        self.palette = palette
    }

    var body: some View {
        HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
            SettingRowIcon(icon, palette: palette)
            title
                .font(.body)
                .foregroundStyle(Color(uiColor: .label))
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}
